import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/services.dart';

import 'diagnostics.dart';
import 'models.dart';
import 'share_files.dart';
import 'sport_def.dart';
import 'workout.dart';

/// Everything the UI needs from the device. The real implementation talks to the Android
/// service and the Rust core; tests use a fake.
abstract class Backend {
  Future<PermissionState> permissions();
  Future<PermissionState> requestPermissions();

  /// Asks for Android's notification permission alone (13 and newer), for an indoor recording,
  /// which needs no location. Never required.
  Future<void> requestNotifications();

  /// Opens Android's notification settings for Waypoint.
  Future<void> openNotificationSettings();

  /// Starts recording [sport] with its options. [imperial] chooses miles for sound cues and
  /// the notification. [intervals] is an interval workout's steps (IntervalPlan.stepsJson).
  Future<void> start(
    int sport, {
    bool autoPause = true,
    bool cues = false,
    bool imperial = false,
    String? intervals,
    bool indoor = false,
    String? voice,
  });
  Future<void> stop();

  /// Whether location is on and how good the latest GPS fix is, for Record's GPS tile. Asking
  /// keeps a light GPS listener running for half a minute. Null where unknown.
  Future<GpsState?> gpsState();

  /// True when Android may stop Waypoint in the background to save battery, which can end a
  /// long recording early. Null if unknown.
  Future<bool?> batteryRestricted();

  /// Shows Android's prompt to let Waypoint keep running in the background.
  Future<void> requestBatteryExemption();

  /// Ends the recording but keeps it unsaved, so the person can name it, change it or discard it.
  Future<void> finishRecording();

  /// A summary of the recording waiting to be saved or discarded, for the finish screen.
  Future<ActivitySummary?> analyzePending();
  Future<void> pause(bool paused);
  Future<void> lap();

  /// True while a finished recording is still being written to the log.
  Future<bool> saving();

  /// Null when nothing is recording.
  Future<LiveStatus?> status();

  Future<PendingRecovery?> pending();
  Future<void> recover();
  Future<void> discardPending();

  /// Saves the pending recording. Returns the id of the new activity.
  Future<String?> savePending(String? name);

  Future<List<LogItem>> list();

  /// Medals worked out on this phone from the whole log: `earned` (key, earned_ms, activity_id)
  /// and `ahead` (keys). [goal] is the weekly streak goal, [offsetMs] the local clock's offset.
  /// [offsets]: the phone's clock changes ([from ms, offset ms], oldest first, [clockChanges]),
  /// so each activity's week is on the clock of its own time.
  Future<Map<String, dynamic>> medals({
    required int goal,
    required int offsetMs,
    required bool monday,
    List<List<int>> offsets = const [],
  });
  Future<ActivitySummary> get(String id);
  Future<void> delete(String id);

  /// Opens the system file picker. Returns the activity id, or null if cancelled; [already] when
  /// the file was a workout already in the Log (it was joined into that entry, core same.rs).
  Future<({String id, bool already})?> importFile();

  /// Health Connect on this phone: 'available'; 'missing' (an older phone without the Health
  /// Connect app); 'update' (the app is there, too old); or 'none' (this phone cannot have it,
  /// or there is no Android layer). HealthConnectBridge.kt status.
  Future<String> healthStatus();

  /// The Health Connect read permissions granted to Waypoint.
  Future<List<String>> healthGranted();

  /// Whether Health Connect here can let Waypoint read other apps' routes at all (older
  /// versions share a route only with the app that recorded it).
  Future<bool> healthRoutesPossible();

  /// Shows Health Connect's own screen to allow reading; returns what was allowed.
  Future<List<String>> healthRequest();

  /// Opens the store page to get or update Health Connect. False when there is no store.
  Future<bool> healthInstall();

  /// Opens Health Connect's own page for what Waypoint may read and save (its main settings on
  /// older phones). False when it could not open.
  Future<bool> healthManage();

  /// The Health Connect app's icon on this phone (PNG), or null when it is not there.
  Future<Uint8List?> healthConnectIcon();

  /// Saving finished recordings to Health Connect (HealthWriteBack.kt): the person's choice
  /// (off by default; the route separately) and what Health Connect allows.
  Future<HealthWrite> healthWriteSettings();
  Future<void> healthWriteSet({required bool on, required bool route});

  /// Health Connect's own screen, asking to save workouts (and their route when [route]).
  Future<void> healthWriteRequest({required bool route});

  /// Workouts other apps wrote to Health Connect since [sinceMs], newest first.
  Future<List<HealthWorkout>> healthWorkouts(int sinceMs);

  /// Brings one of them into the Log. The new activity id, or the one already there.
  Future<HealthImport> healthImport(String id);

  /// The source ids of activities imported from elsewhere ("hc:..."), to mark what is in the Log.
  Future<Set<String>> importedIds();

  /// Lets the person choose their Strava archive (a ZIP). Null when cancelled. It stays open, read
  /// where it is, until [archiveClose].
  Future<({String path, String name})?> archivePick();

  /// What is in the chosen archive.
  Future<({int total, int withFiles})> archiveScan(String path);

  /// Brings in activities [from] to [from] + [count] of the archive.
  Future<ArchiveStep> archiveImport(String path, int from, {int count = 25});

  /// Lets go of the chosen archive.
  Future<void> archiveClose();

  /// Folder where offline map files (.pmtiles) live.
  Future<String> mapsDir();

  /// A route through [points] that follows paths, for [sport]. Throws RoutingDataMissing when
  /// the area's data is not on the phone, and BackendError when no way is found.
  Future<RoutedLine> routeOnPaths(List<(double, double)> points, int sport);

  /// Where the routing data files go.
  Future<String> routingDir();

  /// A loop of about [lengthM] from ([lat], [lon]) along paths for [sport], heading out towards
  /// [direction] (degrees from north) or wherever the paths suggest when null.
  Future<RoutedLine> loopFrom(
    double lat,
    double lon,
    int lengthM,
    int sport, {
    int? direction,
  });

  /// Opens the file picker for a .pmtiles map. Returns the saved file name, or null if cancelled.
  Future<String?> importMap();

  Future<List<RouteItem>> routes();
  Future<RouteDetail> route(String id);

  /// [elevations], one per point when known (routes drawn along paths), give the real climb.
  Future<String> saveRoute(
    String name,
    int sport,
    List<(double, double)> points, {
    List<double?>? elevations,
  });
  Future<String> routeFromActivity(String activityId, String name);
  Future<String?> importRoute();
  Future<void> deleteRoute(String id);

  /// Writes a saved route as a GPX file in the app's temporary exports folder.
  Future<ShareFile> prepareRouteFile(String id);

  /// Opens the Android chooser for a saved route's GPX file (no Waypoint sheet; prefer
  /// showWpShareRoute in share_actions.dart).
  Future<void> shareRoute(String id);

  /// The last position the phone knows, without turning the GPS on. Null if none.
  Future<PhoneLocation?> lastLocation();

  /// A new position fix (up to 20 seconds), or the last known one when none arrives.
  Future<PhoneLocation?> freshLocation();

  // ---- entering and editing activities ----

  /// Saves an activity typed in by hand. Returns its id.
  Future<String> addManual({
    required String name,
    required int sport,
    required int startMs,
    required int durationS,
    double? distanceM,
    String notes = '',
    PoolSwim? pool,
  });

  /// [effort]: how hard it felt, 1 to 10; 0 clears it. For an activity typed in by hand,
  /// [startMs], [durationS] and [distanceM] change it too (a negative distance clears it).
  Future<void> editActivity(
    String id, {
    String? name,
    String? notes,
    int? sport,
    int? effort,
    String? variant,
    int? startMs,
    int? durationS,
    double? distanceM,
  });

  /// The exercise library (core/data/exercises.json, built into the app).
  Future<List<Exercise>> exerciseLibrary();

  /// Writes the strength workout so far into the running recording (crash-safe).
  Future<void> setWorkout(WorkoutLog log);

  /// The workout of the running recording, if any (after the app was opened again).
  Future<WorkoutLog?> currentWorkout();

  /// The last time each exercise was done: its done sets.
  Future<Map<String, List<WorkoutSet>>> workoutLast(List<String> exercises);

  /// Every exercise you have done, most recent first, with its bests.
  Future<List<ExerciseSummary>> exerciseSummary();

  /// One exercise across every saved workout: sessions (newest first) and bests.
  Future<ExerciseHistory> exerciseHistory(String exercise);

  /// The records a saved workout set against the ones before it.
  Future<List<WorkoutRecord>> workoutRecords(String id);

  /// Replaces a saved workout's sets.
  Future<void> setActivityWorkout(String id, WorkoutLog? log);

  /// Strength routines and your own exercises: (store id, JSON) for each.
  Future<List<(String, Map<String, dynamic>)>> strengthList();

  /// Saves one under [id] (32 hex digits), replacing what was there.
  Future<void> strengthPut(String id, Map<String, dynamic> item);

  Future<void> strengthDelete(String id);

  /// Indoors: sets the distance to what the treadmill or trainer said (metres), keeping the
  /// recording's shape. Returns the factor applied.
  Future<double> setIndoorDistance(String id, double metres);

  /// After [setIndoorDistance] on a recording measured by steps: teaches the step length.
  /// True when it did.
  Future<bool> learnStride(int startMs, double factor);

  /// What the activity would look like trimmed to this window. Saves nothing.
  Future<ActivitySummary> trimPreview(String id, int startMs, int endMs);
  Future<void> trim(String id, int startMs, int endMs);

  /// Splits into two activities (the original is replaced). Returns the two new ids.
  Future<List<String>> split(String id, int atMs);

  /// Joins two activities of the same sport (both are replaced). Returns the new id.
  Future<String> merge(String a, String b);

  // ---- logbook ----

  /// Totals per "week", "month" or "year", newest first, optionally for one sport.
  Future<List<PeriodTotal>> logTotals(String period, {int? sport});
  Future<List<CalendarDay>> logCalendar(int year, int month);
  Future<List<PersonalRecord>> logRecords(int sport);

  // ---- Bluetooth heart-rate strap ----

  Future<bool> hrPermission();
  Future<bool> hrRequestPermission();

  /// Cadence from the step counter: whether it may run, and asking (Physical activity).
  Future<bool> stepsPermission();
  Future<bool> stepsRequestPermission();

  /// Recording indoors: whether Android lets it run, and asking (Physical activity, needed on
  /// Android 14 and newer whether or not the phone has a step counter).
  Future<bool> indoorPermission();
  Future<bool> indoorRequestPermission();

  /// Looks for straps for a few seconds.
  Future<List<HrDevice>> hrScan();
  Future<void> hrConnect(String address, String name);
  Future<void> hrDisconnect();
  Future<HrStatus> hrStatus();

  /// The strap used last time, if any.
  Future<HrDevice?> hrSaved();

  // ---- every Bluetooth sensor kind (SensorHub.kt) ----

  /// Looks for sensors of every kind for a few seconds.
  Future<List<FoundSensor>> sensorsScan();
  Future<void> sensorsConnect(FoundSensor s);

  /// Every paired sensor, connected or not, with its fresh values.
  Future<List<PairedSensor>> sensorsStatus();
  Future<void> sensorsForget(String address);

  /// Deletes everything Waypoint keeps on this phone, as Android's Clear storage does; Android
  /// closes the app when it is done (erase_phone.dart).
  Future<void> erasePhone();

  /// When Waypoint was first installed on this phone (ms since 1970). With no saved settings, an
  /// old install means its data was cleared (erase_phone.dart, ClearedWelcomePage).
  Future<int> installedAtMs();

  /// Sets the home-screen icon (ADR 0020): [accent] is an accent's name, or null for the
  /// default black-on-white icon. Android only for now.
  Future<void> setAppIcon(String? accent);

  /// Exports to a temporary file and opens the system share sheet.
  Future<void> share(String id, String format);

  /// Exports an activity as [format] (gpx, tcx or fit) into the app's temporary exports folder
  /// (earlier temporary copies are deleted). Nothing is shown or sent.
  Future<ShareFile> prepareActivityFile(String id, String format);

  /// Writes a picture made by the app into the temporary exports folder as `<name>.png`.
  Future<ShareFile> preparePicture(Uint8List png, String name);

  /// Hands a prepared file to the person: the chooser, a "save as" picker, the clipboard, one
  /// chosen app or the Photos library. Only what the person picks leaves the app; the file is
  /// given read-only. Throws [BackendError] with a calm message on failure.
  Future<ShareOutcome> deliver(ShareFile file, ShareAction action);

  /// Battery charge in percent, or null if unknown.
  Future<int?> batteryPercent();

  /// Keeps the screen on while true (used while recording).
  Future<void> keepAwake(bool on);

  /// Saved app settings (a few short text values kept on the phone).
  Future<Map<String, String>> prefsGet();
  Future<void> prefsSet(String key, String value);

  /// One step of the places list in the Rust core (ADR 0032; ffi places_api.rs): the zones, the
  /// areas made for you, and the circles hiding each item's ends.
  Future<Map<String, dynamic>> placesStep(
    String method, [
    Map<String, Object?> args = const {},
  ]);

  // ---- account ----

  /// Runs one account step in the Rust core (docs/api/account-protocol.md) and returns its reply.
  /// A problem comes back as a [BackendError] whose message is a short code such as
  /// `login_failed`.
  Future<Map<String, dynamic>> accountStep(
    String method, [
    Map<String, Object?> args = const {},
  ]);

  /// The saved sign-in (JSON text), kept encrypted on the phone. Null when signed out.
  Future<String?> accountLoad();
  Future<void> accountSave(String json);
  Future<void> accountClear();

  /// Camera permission, used only to read a pairing code when adding a device.
  Future<bool> cameraPermission();

  /// True on Wi-Fi (or any connection that is not metered), so big downloads cost nothing.
  Future<bool> networkUnmetered();
  Future<bool> requestCameraPermission();

  /// What this phone is called ("Galaxy A13"), for the device list. May be empty.
  Future<String> deviceName();

  /// Passkeys (docs/adr/0012-passkeys.md): whether this phone can use them, and the two
  /// Credential Manager steps. Each takes the WebAuthn options as JSON and returns the phone's
  /// answer as JSON; a closed or refused request throws [PasskeyFailure].
  Future<bool> passkeySupported();
  Future<String> passkeyCreate(String requestJson);
  Future<String> passkeyGet(String requestJson);

  /// Gives the core back the account's master key after a restart (the Android Keystore keeps
  /// it). False when there is none, so the person has to log in again before syncing.
  Future<bool> accountRestoreKey();

  /// Runs one sync step in the Rust core against the phone's own database.
  Future<Map<String, dynamic>> syncStep(
    String method, [
    Map<String, Object?> args = const {},
  ]);

  /// Copies text marked as sensitive and clears it from the clipboard after a minute.
  Future<void> copySensitive(String text);

  /// Turns screenshot and screen-recording protection on or off for the app's window.
  Future<void> secureScreen(bool on);

  /// Opens the system "save as" picker. True when the file was written, false when cancelled.
  Future<bool> saveText(String name, String text);

  /// Export all: every activity in one .zip where the person chooses (one [format] file per
  /// activity with a track, and activities.csv with all of them). Returns how many went in, or
  /// null when the person cancelled.
  Future<int?> exportAll(String format);

  /// Opens the system share sheet with a picture made by the app (a share card).
  Future<void> shareImage(Uint8List png, String name);

  // ---- profile photos ----

  /// Opens the system photo picker for a "cover" or an "avatar". The picture comes back upright
  /// and re-encoded (none of the original file's data) at up to 2048 pixels a side, for the crop
  /// screen; [profilePhotoCrop] then cuts it. Null when cancelled.
  Future<Uint8List?> profilePhotoPick(String kind);

  /// Cuts [crop] from [preview] (from [profilePhotoPick]) and returns the photo to keep and send:
  /// scaled to the kind's size and compressed, with nothing but the picture in it.
  Future<Uint8List> profilePhotoCrop(
    Uint8List preview,
    String kind,
    PhotoCrop crop,
  );

  /// Whether the photo at [path] looks explicit, checked on this phone (content_checks.dart);
  /// null when the check cannot run on this phone. Throws [ContentUnreadable] when this file
  /// cannot be read or checked.
  Future<bool?> contentExplicit(String path);

  /// Whether the photo at [path] looks violent or gory, checked on this phone; run only when
  /// posting or reporting (the check is heavier). Null when it cannot run; throws
  /// [ContentUnreadable] when this file cannot be read or checked.
  Future<bool?> contentViolent(String path);

  /// What [frames] frames spread through the video at [path] show: "nudity" or "violence"
  /// (each looked for only when asked), or null when neither, or when the check cannot run.
  /// Throws [ContentUnreadable] when no frame can be read.
  Future<String?> contentVideo(
    String path, {
    required int frames,
    bool nudity = true,
    bool violence = false,
  });

  /// The copy of a profile photo kept on this phone for [owner] (an account id), or null.
  Future<Uint8List?> profilePhotoLoad(String owner, String kind);
  Future<void> profilePhotoStore(String owner, String kind, Uint8List bytes);
  Future<void> profilePhotoRemove(String owner, String kind);
}

/// The photo check could not read or check a file (damaged, an unusual format, too large to
/// open): the picture counts as not checked and is shown blurred (content_checks.dart).
class ContentUnreadable implements Exception {
  const ContentUnreadable();
}

/// Something the phone's native side or the core could not do. [message] is in plain words, for
/// people; [detail] is what the core or Android said (a short code such as `blob_refused`, or a
/// technical message), for code that acts on it and for the app log, never for the screen
/// (full review 2026-11-17).
class BackendError implements Exception {
  BackendError(this.message, {String? detail}) : detail = detail ?? message;
  final String message;
  final String detail;
  @override
  String toString() => message;
}

/// What a native or core error says, in plain words: a known core message as a sentence, a
/// message already written for people as it is, and anything technical (a code, a parser or Java
/// message, a class name) as a plain sentence with what to do. Not every message is known, so
/// the test is what it looks like: a sentence starting with a capital and nothing technical.
String plainError(String code, String? raw) {
  const tryAgain = 'Something went wrong. Try again.';
  if (code == 'busy') return 'Waypoint is busy with something else. Try again in a moment.';
  final r = raw?.trim() ?? '';
  if (r.isEmpty) return tryAgain;
  for (final (start, plain) in _knownErrors) {
    if (r.startsWith(start)) return plain;
  }
  for (final (pattern, plain) in _systemErrors) {
    if (pattern.hasMatch(r)) return plain;
  }
  if (_technical.hasMatch(r) || !RegExp(r'^[A-Z]').hasMatch(r)) return tryAgain;
  return r;
}

/// Messages the core gives that a person may see, as plain sentences (by how they begin).
const _knownErrors = [
  ('unsupported file type', 'Waypoint can import GPX, TCX and FIT files. Choose one of those.'),
  ('routes can be imported from .gpx', 'Routes can be imported from GPX files. Choose one of those.'),
  ('invalid XML', _unreadableFile),
  ('file is not valid text', _unreadableFile),
  ('unknown format', _unreadableFile),
  ('not a valid', _unreadableFile),
  ('file contains no route or track points', 'That file has no route or track in it.'),
  ('that file is too large to import', 'That file is too large to import (over 128 MB).'),
  ('that file has more points than any real', 'That file has more points than any real activity, so it was not imported.'),
  ('recording has no samples', 'Nothing was recorded yet, so there is nothing to save.'),
  ('a recording is already running', 'A recording is already running.'),
  ('no recording is running', 'No recording is running.'),
  ('an activity needs a name', 'Give the activity a name.'),
  ('this activity has no GPS track', 'This activity has no GPS track to make a route from.'),
  ('this activity has no time to change', 'This activity has no time to change.'),
  ('only recordings made in Waypoint', 'Only activities recorded in Waypoint can be written there.'),
  ('not a routine, an exercise or a session plan', 'That file is not a routine, an exercise or a session plan.'),
];

const _unreadableFile =
    'That file could not be read. It may be damaged or cut short. Export it again and try once more.';

/// Operating-system messages that pass for sentences ("Permission denied"), each said plainly
/// (review LOW 2026-11-25).
final _systemErrors = [
  (RegExp(r'No space left|ENOSPC|disk full', caseSensitive: false),
      'Your phone is out of storage space. Free some space and try again.'),
  (RegExp(r'Permission denied|EACCES|Operation not permitted|EPERM|Read-only file system', caseSensitive: false),
      'Android did not let Waypoint use that file or folder. Try again, or choose another.'),
  (RegExp(r'No such file|ENOENT|FileNotFound', caseSensitive: false),
      'That file is no longer there. Choose it again.'),
  (RegExp(r'Connection|timed out|Broken pipe|Network is unreachable|Software caused', caseSensitive: false),
      'The connection dropped. Check it and try again.'),
  (RegExp(r'Too many open files|Out of memory|OutOfMemory', caseSensitive: false),
      'Your phone is short of memory right now. Close other apps and try again.'),
];

/// What gives a message away as written for developers.
final _technical = RegExp(
  r'Exception|Error\b|java\.|kotlin\.|android\.|null object|\bnull\b|::|[{}<>\[\]]|errno|os error|'
  r'0x[0-9a-fA-F]|\bSQL|sqlite|serde|JSON|XML|line \d|column \d|panicked|unexpected|invalid|'
  r'\b[a-z]+_[a-z_]+\b|\bat [\w.$]+\(',
);

/// Why a passkey request did not finish: [code] is "cancelled" (the person closed the sheet),
/// "none" (no passkey for this server on the phone), "unsupported" (Android too old), or
/// "failed: 'reason'".
class PasskeyFailure extends BackendError {
  PasskeyFailure(this.code) : super(code);
  final String code;
}

/// A route that follows real paths (BRouter on the phone, docs/adr/0010-routing-engine.md).
class RoutedLine {
  const RoutedLine(
    this.points,
    this.distanceM,
    this.ascentM, {
    this.elevations = const [],
  });
  final List<(double, double)> points;
  final double distanceM;
  final double ascentM;

  /// Height at each point, from the path data (empty when there is none).
  final List<double?> elevations;
}

/// The routing data for part of the way is not on this phone yet ([tiles], 5 by 5 degrees).
class RoutingDataMissing extends BackendError {
  RoutingDataMissing(this.tiles)
    : super(
        'The path data for this area is not on this phone yet. It is fetched with the maps for the places you go.',
      );
  final List<String> tiles;
}

/// The routing data file (5 by 5 degrees, named by its south-west corner, as BRouter names
/// them: E5_N45, E0_N45).
String routingTileOf(double lat, double lon) {
  final lo = ((lon + 180) / 5).floor() * 5 - 180;
  final la = ((lat + 90) / 5).floor() * 5 - 90;
  return '${lo < 0 ? 'W' : 'E'}${lo.abs()}_${la < 0 ? 'S' : 'N'}${la.abs()}';
}

class NativeBackend implements Backend {
  NativeBackend([MethodChannel? channel])
    : _ch = channel ?? const MethodChannel('org.waypoint/native');
  final MethodChannel _ch;

  Future<T?> _call<T>(String method, [Object? args]) async {
    try {
      return await _ch.invokeMethod<T>(method, args);
    } on PlatformException catch (e) {
      final detail = e.message ?? e.code;
      final plain = plainError(e.code, e.message);
      if (plain != e.message) AppLog.add('native $method', '${e.code}: $detail');
      throw BackendError(plain, detail: detail);
    } on MissingPluginException {
      throw BackendError('This feature is only available in the phone app.');
    }
  }

  Map<String, dynamic> _decode(String s) =>
      jsonDecode(s) as Map<String, dynamic>;

  Future<String> _store(
    String method, [
    Map<String, Object?> args = const {},
  ]) async {
    final r = await _call<String>('store', {
      'method': method,
      'args': jsonEncode(args),
    });
    return r ?? 'null';
  }

  PermissionState _perm(Map<Object?, Object?>? m) => PermissionState(
    location: m?['location'] == true,
    notifications: m?['notifications'] == true,
  );

  @override
  Future<PermissionState> permissions() async =>
      _perm(await _call<Map<Object?, Object?>>('permissions'));

  @override
  Future<PermissionState> requestPermissions() async =>
      _perm(await _call<Map<Object?, Object?>>('requestPermissions'));

  @override
  Future<void> requestNotifications() => _call<void>('requestNotifications');

  @override
  Future<void> openNotificationSettings() async {
    await _call<Object?>('openNotificationSettings');
  }

  @override
  Future<void> start(
    int sport, {
    bool autoPause = true,
    bool cues = false,
    bool imperial = false,
    String? intervals,
    bool indoor = false,
    String? voice,
  }) => _call('start', {
    'sport': sport,
    'autoPause': autoPause,
    'cues': cues,
    'voice': ?voice,
    'imperial': imperial,
    'intervals': ?intervals,
    'indoor': indoor,
    // The service shows the sport's name, and takes indoor distance only from sources that
    // can measure this sport honestly (plan-stage5 3a).
    'sportName': sportByCode(sport).name,
    'sources': indoorSources(sportByCode(sport)).join(','),
  });

  @override
  Future<bool?> batteryRestricted() => _call<bool>('batteryRestricted');

  @override
  Future<GpsState?> gpsState() async {
    final s = await _call<String>('gpsState');
    if (s == null) return null;
    return GpsState.fromJson(jsonDecode(s) as Map<String, dynamic>);
  }

  @override
  Future<void> requestBatteryExemption() => _call('requestBatteryExemption');

  @override
  Future<void> stop() => _call('stop');

  @override
  Future<void> finishRecording() => _call('finish');

  @override
  Future<ActivitySummary?> analyzePending() async {
    final s = await _call<String>('analyzePending');
    return s == null ? null : ActivitySummary.fromJson(_decode(s));
  }

  @override
  Future<void> pause(bool paused) => _call('pause', {'paused': paused});

  @override
  Future<void> lap() => _call('lap');

  @override
  Future<bool> saving() async => (await _call<bool>('saving')) ?? false;

  @override
  Future<LiveStatus?> status() async {
    final s = await _call<String>('status');
    if (s == null) return null;
    final j = _decode(s);
    if (j['running'] != true) return null;
    return LiveStatus.fromJson(j['status'] as Map<String, dynamic>);
  }

  @override
  Future<PendingRecovery?> pending() async {
    final s = await _call<String>('pending');
    return s == null ? null : PendingRecovery.fromJson(_decode(s));
  }

  @override
  Future<void> recover() => _call('recover');

  @override
  Future<void> discardPending() => _call('discardPending');

  @override
  Future<String?> savePending(String? name) async {
    final s = await _call<String>('savePending', {'name': name});
    return s == null ? null : _decode(s)['id'] as String?;
  }

  @override
  Future<List<LogItem>> list() async {
    final s = await _store('store_list');
    // The whole log, charts and all: read on another isolate so a long log never stalls the
    // screen. Small answers are read here, where starting an isolate would cost more.
    if (s.length < 64 * 1024) return _logItems(s);
    return Isolate.run(() => _logItems(s));
  }

  static List<LogItem> _logItems(String s) => (jsonDecode(s) as List)
      .map((e) => LogItem.fromJson(e as Map<String, dynamic>))
      .toList();

  @override
  Future<Map<String, dynamic>> medals({
    required int goal,
    required int offsetMs,
    required bool monday,
    List<List<int>> offsets = const [],
  }) async => _decode(
    await _store('store_medals', {'goal': goal, 'offset_ms': offsetMs, 'monday': monday, 'offsets': offsets}),
  );

  @override
  Future<ActivitySummary> get(String id) async =>
      ActivitySummary.fromJson(_decode(await _store('store_get', {'id': id})));

  @override
  Future<void> delete(String id) async {
    await _store('store_delete', {'id': id});
  }

  @override
  Future<({String id, bool already})?> importFile() async {
    final s = await _call<String>('importFile');
    if (s == null) return null;
    final j = _decode(s);
    return (id: j['id'] as String, already: j['duplicate'] != null);
  }

  @override
  Future<String> healthStatus() async =>
      await _call<String>('hcStatus') ?? 'none';

  @override
  Future<List<String>> healthGranted() async =>
      (await _call<List<Object?>>('hcGranted') ?? const []).cast<String>();

  @override
  Future<List<String>> healthRequest() async =>
      (await _call<List<Object?>>('hcRequest') ?? const []).cast<String>();

  @override
  Future<bool> healthInstall() async => await _call<bool>('hcInstall') ?? false;

  @override
  Future<bool> healthManage() async => await _call<bool>('hcManage') ?? false;

  @override
  Future<bool> healthRoutesPossible() async =>
      await _call<bool>('hcRoutesPossible') ?? false;

  @override
  Future<Uint8List?> healthConnectIcon() => _call<Uint8List>('hcIcon');

  @override
  Future<HealthWrite> healthWriteSettings() async {
    final s = await _call<String>('hcWriteSettings');
    if (s == null) return const HealthWrite();
    final j = jsonDecode(s) as Map<String, dynamic>;
    return HealthWrite(
      on: j['on'] as bool? ?? false,
      route: j['route'] as bool? ?? false,
      allowed: j['allowed'] as bool? ?? false,
      routeAllowed: j['route_allowed'] as bool? ?? false,
    );
  }

  @override
  Future<void> healthWriteSet({required bool on, required bool route}) =>
      _call<void>('hcWriteSet', {'on': on, 'route': route});

  @override
  Future<void> healthWriteRequest({required bool route}) =>
      _call<void>('hcRequest', {'write': true, 'route': route});

  @override
  Future<List<HealthWorkout>> healthWorkouts(int sinceMs) async {
    final s = await _call<String>('hcSessions', {'since_ms': sinceMs});
    if (s == null) return const [];
    return [
      for (final j in (jsonDecode(s) as List).cast<Map<String, dynamic>>())
        HealthWorkout.fromJson(j),
    ];
  }

  @override
  Future<HealthImport> healthImport(String id) async {
    final s = await _call<String>('hcImport', {'id': id});
    final j = _decode(s ?? '{}');
    return HealthImport(
      id: j['id'] as String? ?? '',
      duplicate: j['duplicate'] as String?,
      filled: (j['filled'] as List? ?? const []).cast<String>(),
    );
  }

  @override
  Future<({String path, String name})?> archivePick() async {
    final m = await _call<Map<Object?, Object?>>('archivePick');
    if (m == null) return null;
    return (path: m['path'] as String, name: m['name'] as String? ?? 'archive');
  }

  @override
  Future<({int total, int withFiles})> archiveScan(String path) async {
    final j = _decode(
      await _call<String>('archiveScan', {'path': path}) ?? '{}',
    );
    return (
      total: (j['total'] as num?)?.toInt() ?? 0,
      withFiles: (j['with_files'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  Future<ArchiveStep> archiveImport(
    String path,
    int from, {
    int count = 25,
  }) async {
    final j = _decode(
      await _call<String>('archiveImport', {
            'path': path,
            'from': from,
            'count': count,
          }) ??
          '{}',
    );
    return ArchiveStep.fromJson(j);
  }

  @override
  Future<void> archiveClose() => _call<void>('archiveClose');

  @override
  Future<Set<String>> importedIds() async {
    final s = await _call<String>('storeSourceIds');
    if (s == null) return const {};
    return {
      for (final v in (_decode(s)['ids'] as List? ?? const [])) v as String,
    };
  }

  @override
  Future<void> share(String id, String format) async =>
      _deliver(await prepareActivityFile(id, format), ShareAction.share);

  @override
  Future<void> shareImage(Uint8List png, String name) async =>
      _deliver(await preparePicture(png, name), ShareAction.share);

  @override
  Future<ShareFile> prepareActivityFile(String id, String format) async =>
      _prepared(
        await _call<Map<Object?, Object?>>('prepareActivityFile', {
          'id': id,
          'format': format,
        }),
      );

  @override
  Future<ShareFile> preparePicture(Uint8List png, String name) async =>
      _prepared(
        await _call<Map<Object?, Object?>>('preparePicture', {
          'png': png,
          'name': name,
        }),
      );

  ShareFile _prepared(Map<Object?, Object?>? m) {
    final name = m?['name'];
    if (name is! String || name.isEmpty) {
      throw BackendError('Could not make the file. Try again.');
    }
    return ShareFile(name);
  }

  @override
  Future<ShareOutcome> deliver(ShareFile file, ShareAction action) =>
      _deliver(file, action);

  Future<ShareOutcome> _deliver(ShareFile file, ShareAction action) async =>
      ShareOutcome.parse(
        await _call<String>('deliver', {
          'name': file.name,
          'action': action.name,
        }),
      );

  @override
  Future<int?> batteryPercent() async => _call<int>('battery');

  @override
  Future<void> keepAwake(bool on) => _call('keepAwake', {'on': on});

  /// Settings that say where you live or about your body, unsent posts, challenge totals and a
  /// running live share (who watches; live_resume.dart), and each activity's post words and the
  /// keys of its sent photos (`extras.`, review A9):
  /// kept sealed in the encrypted database, not in the plain settings file (full review
  /// 2026-11-17; the DPIA says they are encrypted at rest). Callers use them like any setting.
  static bool sealedPref(String key) =>
      key.startsWith('body.') ||
      key == 'privacy.zones' ||
      key == 'privacy.ends' ||
      key == 'posts.pending' ||
      key == 'posts.takedown' ||
      key == 'live.share' ||
      key.startsWith('extras.') ||
      key.startsWith('entry:');

  Map<String, String>? _secrets;

  /// Writes to the sealed settings one at a time (each writes the whole map).
  Future<void> _secretsWrite = Future.value();

  /// Runs [step] after the writes before it, whether they worked or not: one failed write never
  /// stops the next (independent review 2026-11-25, A4). Its own failure reaches its caller.
  Future<void> _sealedStep(Future<void> Function() step) {
    final run = _secretsWrite.then((_) => step());
    _secretsWrite = run.then<void>((_) {}, onError: (Object _) {});
    return run;
  }

  /// The first read, shared: two reads at once make one, and a read that ends after a write
  /// never replaces what the write kept (review LOW 2026-11-25).
  Future<Map<String, String>>? _secretsLoading;

  Future<Map<String, String>> _sealedPrefs() {
    final known = _secrets;
    if (known != null) return Future.value(known);
    return _secretsLoading ??= _loadSealedPrefs().whenComplete(
      () => _secretsLoading = null,
    );
  }

  Future<Map<String, String>> _loadSealedPrefs() async {
    final r = _decode(await _store('store_secret_get'));
    final v = r['value'];
    final m = <String, String>{};
    if (v is String && v.isNotEmpty) {
      for (final e in (jsonDecode(v) as Map<String, dynamic>).entries) {
        m[e.key] = '${e.value}';
      }
    }
    return _secrets ??= m;
  }

  Future<void> _saveSealedPrefs(Map<String, String> m) =>
      _store('store_secret_set', {'value': jsonEncode(m)});

  @override
  Future<Map<String, String>> prefsGet() async {
    final s = await _call<String>('prefsGet');
    final plain = s == null ? <String, String>{} : _decode(s).map((k, v) => MapEntry(k, v.toString()));
    // Loaded first, so what is returned below includes it.
    await _sealedPrefs();
    // Once: values from before are moved out of the plain file.
    final moving = {
      for (final e in plain.entries)
        if (sealedPref(e.key) && e.value.isNotEmpty) e.key: e.value,
    };
    if (moving.isNotEmpty) {
      await _sealedStep(() async {
        // Changed on a copy, kept only once saved: a failed save shows nothing it did not keep.
        final next = {...await _sealedPrefs()};
        for (final e in moving.entries) {
          next.putIfAbsent(e.key, () => e.value);
        }
        await _saveSealedPrefs(next);
        _secrets = next;
        for (final k in moving.keys) {
          await _call('prefsSet', {'key': k, 'value': ''});
        }
      });
    }
    plain.removeWhere((k, _) => sealedPref(k));
    return {...plain, ...?_secrets};
  }

  @override
  Future<void> prefsSet(String key, String value) async {
    if (!sealedPref(key)) return _call('prefsSet', {'key': key, 'value': value});
    await _sealedStep(() async {
      final next = {...await _sealedPrefs()};
      if (value.isEmpty) {
        next.remove(key);
      } else {
        next[key] = value;
      }
      await _saveSealedPrefs(next);
      _secrets = next;
      // A cleared value must not come back from a copy left in the plain file by an older
      // version (the move above keeps what the sealed map lacks; review LOW 2026-11-25).
      if (value.isEmpty) await _call('prefsSet', {'key': key, 'value': ''});
    });
  }

  @override
  Future<Map<String, dynamic>> accountStep(
    String method, [
    Map<String, Object?> args = const {},
  ]) async {
    final s = await _call<String>('account', {
      'method': method,
      'args': jsonEncode(args),
    });
    return s == null ? {} : _decode(s);
  }

  @override
  Future<String?> accountLoad() => _call<String>('accountLoad');

  @override
  Future<bool> cameraPermission() async =>
      await _call<bool>('cameraPermission') ?? false;

  @override
  Future<bool> networkUnmetered() async =>
      await _call<bool>('networkUnmetered') ?? false;

  @override
  Future<bool> requestCameraPermission() async =>
      await _call<bool>('requestCameraPermission') ?? false;

  @override
  Future<String> deviceName() async => await _call<String>('deviceName') ?? '';

  @override
  Future<bool> passkeySupported() async {
    try {
      return await _call<bool>('passkeySupported') ?? false;
    } on BackendError {
      return false;
    }
  }

  @override
  Future<String> passkeyCreate(String requestJson) =>
      _passkey('passkeyCreate', requestJson);

  @override
  Future<String> passkeyGet(String requestJson) =>
      _passkey('passkeyGet', requestJson);

  Future<String> _passkey(String method, String json) async {
    try {
      final r = await _ch.invokeMethod<String>(method, {'request': json});
      if (r == null) throw PasskeyFailure('failed: no answer');
      return r;
    } on PlatformException catch (e) {
      throw PasskeyFailure(
        e.code == 'passkey' ? (e.message ?? 'failed') : 'failed: ${e.message}',
      );
    } on MissingPluginException {
      throw PasskeyFailure('unsupported');
    }
  }

  @override
  Future<bool> accountRestoreKey() async =>
      await _call<bool>('accountRestoreKey') ?? false;

  @override
  Future<Map<String, dynamic>> syncStep(
    String method, [
    Map<String, Object?> args = const {},
  ]) async => _decode(await _store(method, args));

  @override
  Future<Map<String, dynamic>> placesStep(
    String method, [
    Map<String, Object?> args = const {},
  ]) async => _decode(await _store(method, args));

  @override
  Future<void> accountSave(String json) => _call('accountSave', {'json': json});

  @override
  Future<void> accountClear() => _call('accountClear');

  @override
  Future<void> copySensitive(String text) =>
      _call('copySensitive', {'text': text});

  @override
  Future<void> secureScreen(bool on) => _call('secureScreen', {'on': on});

  @override
  Future<bool> saveText(String name, String text) async =>
      await _call<bool>('saveText', {'name': name, 'text': text}) ?? false;

  @override
  Future<int?> exportAll(String format) =>
      _call<int>('exportAll', {'format': format});

  @override
  Future<Uint8List?> profilePhotoPick(String kind) =>
      _call<Uint8List>('profilePhotoPick', {'kind': kind});

  @override
  Future<Uint8List> profilePhotoCrop(
    Uint8List preview,
    String kind,
    PhotoCrop crop,
  ) async {
    final r = await _call<Uint8List>('profilePhotoCrop', {
      'bytes': preview,
      'kind': kind,
      'x': crop.x,
      'y': crop.y,
      'w': crop.w,
      'h': crop.h,
      'turns': crop.turns,
    });
    if (r == null) throw BackendError('could not write the picture');
    return r;
  }

  @override
  Future<bool?> contentExplicit(String path) async {
    final r = await _content('contentCheck', {'path': path});
    return r?['explicit'] as bool?;
  }

  @override
  Future<bool?> contentViolent(String path) async {
    final r = await _content('contentViolence', {'path': path});
    return r?['violent'] as bool?;
  }

  @override
  Future<String?> contentVideo(
    String path, {
    required int frames,
    bool nudity = true,
    bool violence = false,
  }) async {
    final r = await _content('contentVideo', {
      'path': path,
      'frames': frames,
      'nudity': nudity,
      'violence': violence,
    });
    final found = r?['found'] as String?;
    return found == null || found.isEmpty ? null : found;
  }

  /// A photo check on the phone (ContentCheck.kt): null when its model cannot run here; throws
  /// [ContentUnreadable] for a file it could not read or check, whatever went wrong.
  Future<Map<Object?, Object?>?> _content(String method, Map<String, Object?> args) async {
    final Map<Object?, Object?>? r;
    try {
      r = await _ch.invokeMethod<Map<Object?, Object?>>(method, args);
    } on PlatformException catch (e) {
      if (e.code == 'content-model') return null;
      throw const ContentUnreadable();
    } on MissingPluginException {
      return null;
    }
    if (r?['unreadable'] == true) throw const ContentUnreadable();
    return r;
  }

  @override
  Future<Uint8List?> profilePhotoLoad(String owner, String kind) =>
      _call<Uint8List>('profilePhotoLoad', {'owner': owner, 'kind': kind});

  @override
  Future<void> profilePhotoStore(String owner, String kind, Uint8List bytes) =>
      _call('profilePhotoStore', {
        'owner': owner,
        'kind': kind,
        'bytes': bytes,
      });

  @override
  Future<void> profilePhotoRemove(String owner, String kind) =>
      _call('profilePhotoRemove', {'owner': owner, 'kind': kind});

  @override
  Future<List<RouteItem>> routes() async {
    final s = await _store('route_list');
    return (jsonDecode(s) as List)
        .map((e) => RouteItem.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<RouteDetail> route(String id) async =>
      RouteDetail.fromJson(_decode(await _store('route_get', {'id': id})));

  @override
  Future<String> saveRoute(
    String name,
    int sport,
    List<(double, double)> points, {
    List<double?>? elevations,
  }) async {
    final ele = elevations != null && elevations.length == points.length
        ? elevations
        : null;
    final s = await _store('route_save', {
      'name': name,
      'sport': sport,
      'now_ms': DateTime.now().millisecondsSinceEpoch,
      'points': [
        for (var i = 0; i < points.length; i++)
          [points[i].$1, points[i].$2, if (ele?[i] != null) ele![i]],
      ],
    });
    return _decode(s)['id'] as String;
  }

  @override
  Future<String> routeFromActivity(String activityId, String name) async {
    final s = await _store('route_from_activity', {
      'id': activityId,
      'name': name,
      'now_ms': DateTime.now().millisecondsSinceEpoch,
    });
    return _decode(s)['id'] as String;
  }

  @override
  Future<String?> importRoute() async {
    final s = await _call<String>('importRoute');
    return s == null ? null : _decode(s)['id'] as String;
  }

  @override
  Future<void> deleteRoute(String id) async {
    await _store('route_delete', {'id': id});
  }

  @override
  Future<ShareFile> prepareRouteFile(String id) async => _prepared(
    await _call<Map<Object?, Object?>>('prepareRouteFile', {'id': id}),
  );

  @override
  Future<void> shareRoute(String id) async =>
      _deliver(await prepareRouteFile(id), ShareAction.share);

  @override
  Future<PhoneLocation?> lastLocation() => _location('lastLocation');

  @override
  Future<PhoneLocation?> freshLocation() => _location('freshLocation');

  Future<PhoneLocation?> _location(String method) async {
    final s = await _call<String>(method);
    if (s == null) return null;
    final j = _decode(s);
    return PhoneLocation(
      (j['lat'] as num).toDouble(),
      (j['lon'] as num).toDouble(),
      (j['age_s'] as num).toInt(),
    );
  }

  // ---- entering and editing activities ----

  @override
  Future<String> addManual({
    required String name,
    required int sport,
    required int startMs,
    required int durationS,
    double? distanceM,
    String notes = '',
    PoolSwim? pool,
  }) async {
    final s = await _store('manual_add', {
      'pool': ?pool?.toJson(),
      'name': name,
      'sport': sport,
      'start_ms': startMs,
      'duration_s': durationS,
      'distance_m': ?distanceM,
      'notes': notes,
    });
    return _decode(s)['id'] as String;
  }

  @override
  Future<void> editActivity(
    String id, {
    String? name,
    String? notes,
    int? sport,
    int? effort,
    String? variant,
    int? startMs,
    int? durationS,
    double? distanceM,
  }) async {
    await _store('activity_edit', {
      'id': id,
      'name': ?name,
      'notes': ?notes,
      'sport': ?sport,
      'effort': ?effort,
      'variant': ?variant,
      'start_ms': ?startMs,
      'duration_s': ?durationS,
      'distance_m': ?distanceM,
    });
  }

  @override
  Future<List<Exercise>> exerciseLibrary() async {
    final s = await _store('exercise_library');
    return [
      for (final e in jsonDecode(s) as List)
        Exercise.fromJson((e as Map).cast<String, dynamic>()),
    ];
  }

  @override
  Future<void> setWorkout(WorkoutLog log) async {
    await _store('workout_set', {'workout': log.toJson()});
  }

  @override
  Future<WorkoutLog?> currentWorkout() async {
    final v = jsonDecode(await _store('workout_current'));
    return v is Map ? WorkoutLog.fromJson(v.cast<String, dynamic>()) : null;
  }

  @override
  Future<Map<String, List<WorkoutSet>>> workoutLast(
    List<String> exercises,
  ) async {
    final v = _decode(await _store('workout_last', {'exercises': exercises}));
    return {
      for (final e in v.entries)
        e.key: [
          for (final s in e.value as List)
            WorkoutSet.fromJson((s as Map).cast<String, dynamic>()),
        ],
    };
  }

  @override
  Future<List<ExerciseSummary>> exerciseSummary() async => [
    for (final x in jsonDecode(await _store('exercise_summary')) as List)
      ExerciseSummary.fromJson((x as Map).cast<String, dynamic>()),
  ];

  @override
  Future<ExerciseHistory> exerciseHistory(String exercise) async =>
      ExerciseHistory.fromJson(
        _decode(await _store('exercise_history', {'exercise': exercise})),
      );

  @override
  Future<List<WorkoutRecord>> workoutRecords(String id) async => [
    for (final r
        in jsonDecode(await _store('workout_records', {'id': id})) as List)
      WorkoutRecord.fromJson((r as Map).cast<String, dynamic>()),
  ];

  @override
  Future<void> setActivityWorkout(String id, WorkoutLog? log) async {
    await _store('activity_edit', {'id': id, 'workout': log?.toJson()});
  }

  @override
  Future<List<(String, Map<String, dynamic>)>> strengthList() async => [
    for (final x in jsonDecode(await _store('strength_list')) as List)
      ((x as Map)['id'] as String, (x['item'] as Map).cast<String, dynamic>()),
  ];

  @override
  Future<void> strengthPut(String id, Map<String, dynamic> item) async {
    await _store('strength_put', {'id': id, 'item': item});
  }

  @override
  Future<void> strengthDelete(String id) async {
    await _store('strength_delete', {'id': id});
  }

  @override
  Future<ActivitySummary> trimPreview(
    String id,
    int startMs,
    int endMs,
  ) async => ActivitySummary.fromJson(
    _decode(
      await _store('activity_trim_preview', {
        'id': id,
        'start_ms': startMs,
        'end_ms': endMs,
      }),
    ),
  );

  @override
  Future<double> setIndoorDistance(String id, double metres) async {
    final s = await _store('activity_set_distance', {
      'id': id,
      'distance_m': metres,
    });
    return (_decode(s)['factor'] as num).toDouble();
  }

  @override
  Future<bool> learnStride(int startMs, double factor) async =>
      await _call<bool>('indoorLearn', {
        'startMs': startMs,
        'factor': factor,
      }) ??
      false;

  @override
  Future<void> trim(String id, int startMs, int endMs) async {
    await _store('activity_trim', {
      'id': id,
      'start_ms': startMs,
      'end_ms': endMs,
    });
  }

  @override
  Future<List<String>> split(String id, int atMs) async {
    final s = await _store('activity_split', {'id': id, 'at_ms': atMs});
    return (_decode(s)['ids'] as List).cast<String>();
  }

  @override
  Future<String> merge(String a, String b) async =>
      _decode(await _store('activity_merge', {'a': a, 'b': b}))['id'] as String;

  // ---- logbook ----

  int get _offsetS => DateTime.now().timeZoneOffset.inSeconds;

  @override
  Future<List<PeriodTotal>> logTotals(String period, {int? sport}) async {
    final s = await _store('log_totals', {
      'period': period,
      'offset_s': _offsetS,
      'sport': ?sport,
    });
    return (jsonDecode(s) as List)
        .map((e) => PeriodTotal.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<List<CalendarDay>> logCalendar(int year, int month) async {
    final s = await _store('log_calendar', {
      'year': year,
      'month': month,
      'offset_s': _offsetS,
    });
    return (jsonDecode(s) as List)
        .map((e) => CalendarDay.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<List<PersonalRecord>> logRecords(int sport) async {
    final s = await _store('log_records', {'sport': sport});
    return (jsonDecode(s) as List)
        .map((e) => PersonalRecord.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<String> mapsDir() async => (await _call<String>('mapsDir')) ?? '';

  @override
  Future<RoutedLine> routeOnPaths(
    List<(double, double)> points,
    int sport,
  ) async {
    final s = await _call<String>('route', {
      'points': [
        for (final p in points) [p.$1, p.$2],
      ],
      'sport': sport,
    });
    final j = _decode(s ?? '{}');
    final missing = j['missing'];
    if (missing is List && missing.isNotEmpty) {
      throw RoutingDataMissing([for (final m in missing) '$m']);
    }
    final err = j['error'];
    if (err != null) throw BackendError('No path was found there: $err');
    final pts = (j['points'] as List? ?? const []).cast<List>();
    return RoutedLine(
      [
        for (final p in pts)
          ((p[0] as num).toDouble(), (p[1] as num).toDouble()),
      ],
      (j['distance_m'] as num?)?.toDouble() ?? 0,
      (j['ascent_m'] as num?)?.toDouble() ?? 0,
      elevations: [
        for (final p in pts) p.length > 2 ? (p[2] as num?)?.toDouble() : null,
      ],
    );
  }

  @override
  Future<String> routingDir() async =>
      (await _call<String>('routingDir')) ?? '';

  @override
  Future<RoutedLine> loopFrom(
    double lat,
    double lon,
    int lengthM,
    int sport, {
    int? direction,
  }) async {
    final s = await _call<String>('loop', {
      'lat': lat,
      'lon': lon,
      'length': lengthM,
      'sport': sport,
      'direction': ?direction,
    });
    return _routed(_decode(s ?? '{}'));
  }

  RoutedLine _routed(Map<String, dynamic> j) {
    final missing = j['missing'];
    if (missing is List && missing.isNotEmpty) {
      throw RoutingDataMissing([for (final m in missing) '$m']);
    }
    final err = j['error'];
    if (err != null) throw BackendError('No path was found there: $err');
    final pts = (j['points'] as List? ?? const []).cast<List>();
    return RoutedLine(
      [
        for (final p in pts)
          ((p[0] as num).toDouble(), (p[1] as num).toDouble()),
      ],
      (j['distance_m'] as num?)?.toDouble() ?? 0,
      (j['ascent_m'] as num?)?.toDouble() ?? 0,
      elevations: [
        for (final p in pts) p.length > 2 ? (p[2] as num?)?.toDouble() : null,
      ],
    );
  }

  @override
  Future<String?> importMap() async {
    final s = await _call<String>('importMap');
    return s == null ? null : _decode(s)['name'] as String;
  }

  // ---- Bluetooth heart-rate strap ----

  @override
  Future<bool> hrPermission() async =>
      (await _call<bool>('hrPermission')) ?? false;

  @override
  Future<bool> hrRequestPermission() async =>
      (await _call<bool>('hrRequestPermission')) ?? false;

  @override
  Future<bool> stepsPermission() async =>
      (await _call<bool>('stepsPermission')) ?? false;

  @override
  Future<bool> stepsRequestPermission() async =>
      (await _call<bool>('stepsRequestPermission')) ?? false;

  @override
  Future<bool> indoorPermission() async =>
      (await _call<bool>('indoorPermission')) ?? false;

  @override
  Future<bool> indoorRequestPermission() async =>
      (await _call<bool>('indoorRequestPermission')) ?? false;

  @override
  Future<List<FoundSensor>> sensorsScan() async {
    final s = await _call<String>('sensorsScan');
    if (s == null) return const [];
    return [
      for (final j in (jsonDecode(s) as List).cast<Map<String, dynamic>>())
        FoundSensor.fromJson(j),
    ];
  }

  @override
  Future<void> sensorsConnect(FoundSensor s) => _call<void>('sensorsConnect', {
    'address': s.address,
    'name': s.name,
    'kinds': s.kinds,
  });

  @override
  Future<List<PairedSensor>> sensorsStatus() async {
    final s = await _call<String>('sensorsStatus');
    if (s == null) return const [];
    return [
      for (final j in (jsonDecode(s) as List).cast<Map<String, dynamic>>())
        PairedSensor.fromJson(j),
    ];
  }

  @override
  Future<void> sensorsForget(String address) =>
      _call<void>('sensorsForget', {'address': address});

  @override
  Future<void> erasePhone() => _call<void>('erasePhone');

  @override
  Future<int> installedAtMs() async =>
      (await _call<num>('installedAt'))?.toInt() ??
      DateTime.now().millisecondsSinceEpoch;

  @override
  Future<void> setAppIcon(String? accent) =>
      _call<void>('setAppIcon', {'accent': accent});

  @override
  Future<List<HrDevice>> hrScan() async {
    final s = await _call<String>('hrScan');
    return (jsonDecode(s ?? '[]') as List)
        .map((e) => HrDevice.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  @override
  Future<void> hrConnect(String address, String name) =>
      _call('hrConnect', {'address': address, 'name': name});

  @override
  Future<void> hrDisconnect() => _call('hrDisconnect');

  @override
  Future<HrStatus> hrStatus() async {
    final s = await _call<String>('hrStatus');
    return s == null ? HrStatus.none : HrStatus.fromJson(_decode(s));
  }

  @override
  Future<HrDevice?> hrSaved() async {
    final s = await _call<String>('hrSaved');
    return s == null ? null : HrDevice.fromJson(_decode(s));
  }
}

/// A workout another app wrote to Health Connect.
class HealthWorkout {
  const HealthWorkout({
    required this.id,
    required this.startMs,
    required this.endMs,
    required this.sport,
    required this.title,
    required this.app,
    this.indoor = false,
    this.route = 'none',
  });
  final String id;
  final int startMs;
  final int endMs;

  /// 'yes' (its route comes with it), 'blocked' (it has one Health Connect does not share with
  /// Waypoint) or 'none' (none was recorded, as with many watches and bands).
  final String route;

  /// Waypoint's sport key ("running", "cycling", ...).
  final String sport;
  final String title;

  /// The app that wrote it ("Samsung Health", "Fitbit").
  final String app;
  final bool indoor;

  /// Its source id once imported, to match [Backend.importedIds].
  String get sourceId => 'hc:$id';

  factory HealthWorkout.fromJson(Map<String, dynamic> j) => HealthWorkout(
    id: j['id'] as String,
    startMs: (j['start_ms'] as num).toInt(),
    endMs: (j['end_ms'] as num).toInt(),
    sport: j['sport'] as String? ?? 'other',
    title: j['title'] as String? ?? '',
    app: j['app'] as String? ?? '',
    indoor: j['indoor'] == true,
    route: j['route'] as String? ?? 'none',
  );
}

/// What happened to one workout brought in: its activity id, and 'same' (already imported) or
/// 'overlap' (the same workout is already in the Log, recorded here) when it was not added.
class HealthImport {
  const HealthImport({
    required this.id,
    this.duplicate,
    this.filled = const [],
  });
  final String id;
  final String? duplicate;

  /// What it added to the entry already there ("heart rate"), when it was a copy.
  final List<String> filled;
  bool get added => duplicate == null;
}

/// One batch of a Strava archive brought in.
class ArchiveStep {
  const ArchiveStep({
    required this.added,
    required this.already,
    required this.failed,
    required this.next,
    required this.total,
    this.problems = const [],
  });
  final int added, already, failed;

  /// Where the next batch starts; equal to [total] when it is all done.
  final int next;
  final int total;

  /// The first few that could not be read, with why.
  final List<String> problems;

  factory ArchiveStep.fromJson(Map<String, dynamic> j) => ArchiveStep(
    added: (j['added'] as num?)?.toInt() ?? 0,
    already: (j['already'] as num?)?.toInt() ?? 0,
    failed: (j['failed'] as num?)?.toInt() ?? 0,
    next: (j['next'] as num?)?.toInt() ?? 0,
    total: (j['total'] as num?)?.toInt() ?? 0,
    problems: (j['problems'] as List? ?? const []).cast<String>(),
  );
}

/// The part of a picture kept, as chosen on the crop screen (photo_crop_page.dart): turned
/// [turns] quarter turns clockwise, then the rectangle [x], [y], [w], [h] in fractions of the
/// turned picture. [middle] keeps the middle, cut to shape.
class PhotoCrop {
  const PhotoCrop(this.x, this.y, this.w, this.h, {this.turns = 0});
  final double x;
  final double y;
  final double w;
  final double h;
  final int turns;

  /// No choice made: the middle of the upright picture, cut to shape on the phone.
  static const middle = PhotoCrop(0, 0, 0, 0);

  @override
  bool operator ==(Object other) =>
      other is PhotoCrop &&
      other.x == x &&
      other.y == y &&
      other.w == w &&
      other.h == h &&
      other.turns == turns;

  @override
  int get hashCode => Object.hash(x, y, w, h, turns);

  @override
  String toString() => 'PhotoCrop($x, $y, $w, $h, turns: $turns)';
}
