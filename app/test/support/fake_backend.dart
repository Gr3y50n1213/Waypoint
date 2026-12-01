import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:waypoint_app/backend.dart';
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/share_files.dart';
import 'package:waypoint_app/workout.dart';

import 'fake_places.dart';

export 'fake_places.dart';

ActivitySummary sampleSummary({
  String name = 'Morning run',
  String sport = 'run',
  double distanceM = 10200,
  List<String> quality = const [],
  List<RecordEntry> records = const [RecordEntry('10 km', 3100)],
  bool withHr = true,
  int startMs = 1767254400000,
  double? avgCadence,
  // Recorded indoors: no route, distance from a treadmill or steps.
  bool indoor = false,
  // Training load: the heart-rate profile, and the times.
  List<double> hrSeconds = const [],
  double movingS = 3250,
  double elapsedS = 3300,
  int? maxHr,
  int? peakHr,
  bool manual = false,
  // Chart samples in place of the usual ones.
  Charts? charts,
  // A strength workout (Stage 5).
  WorkoutLog? workout,
}) {
  final n = 60;
  return ActivitySummary(
    name: name,
    sport: sport,
    startMs: startMs,
    pointCount: 600,
    distanceM: distanceM,
    elapsedS: elapsedS,
    movingS: movingS,
    elevationGainM: 85,
    elevationLossM: 80,
    avgHr: withHr ? 152 : null,
    maxHr: maxHr ?? (withHr ? 171 : null),
    peakHr: peakHr ?? maxHr ?? (withHr ? 168 : null),
    hrSeconds: hrSeconds,
    manual: manual,
    avgPower: null,
    avgCadence: avgCadence,
    distanceSource: indoor ? 'device' : 'gps',
    splitsKm: [for (var i = 1; i <= 10; i++) Split(i, 1000, 320.0 + i)],
    records: records,
    quality: quality,
    track: indoor
        ? const []
        : [
            for (var i = 0; i < n; i++)
              (47.0 + i * 0.0002, 8.0 + (i % 10) * 0.0001),
          ],
    charts:
        charts ??
        Charts(
          elapsedS: [for (var i = 0; i < n; i++) i * 55.0],
          distanceM: [for (var i = 0; i < n; i++) i * 170.0],
          elevationM: [for (var i = 0; i < n; i++) 400.0 + (i % 12)],
          hrBpm: [for (var i = 0; i < n; i++) withHr ? 140.0 + (i % 20) : null],
          powerW: [for (var i = 0; i < n; i++) null],
          speedMs: [for (var i = 0; i < n; i++) 3.1],
        ),
    workout: workout,
    volumeKg: workout?.volumeKg ?? 0,
    setsDone: workout?.setsDone ?? 0,
  );
}

class FakeBackend implements Backend {
  String? exportedFormat;
  @override
  Future<int?> exportAll(String format) async {
    exportedFormat = format;
    return items.length;
  }

  int notificationSettingsOpened = 0;
  @override
  Future<void> openNotificationSettings() async => notificationSettingsOpened++;
  // Health Connect, for tests: its state, what is allowed, its workouts, and what is imported.
  String health = 'available';
  List<String> healthAllowed = const [];
  List<String> healthAllowOnRequest = const [
    'android.permission.health.READ_EXERCISE',
  ];
  List<HealthWorkout> healthList = const [];
  final Set<String> imported = {};

  @override
  Future<String> healthStatus() async => health;
  @override
  Future<List<String>> healthGranted() async => healthAllowed;
  @override
  Future<List<String>> healthRequest() async {
    calls.add('healthRequest');
    _maybeFail();
    return healthAllowed = healthAllowOnRequest;
  }

  /// Whether Google Play opens, for tests.
  bool hcInstallOpens = true;

  @override
  Future<bool> healthInstall() async {
    calls.add('healthInstall');
    return hcInstallOpens;
  }

  /// Whether Health Connect's page opens, for tests.
  bool hcManageOpens = true;

  /// Whether this Health Connect can grant routes from other apps, for tests.
  bool hcRoutesPossible = true;

  @override
  Future<bool> healthRoutesPossible() async => hcRoutesPossible;

  @override
  Future<bool> healthManage() async {
    calls.add('healthManage');
    return hcManageOpens;
  }

  @override
  Future<List<HealthWorkout>> healthWorkouts(int sinceMs) async => healthList;
  @override
  Future<HealthImport> healthImport(String id) async {
    calls.add('healthImport:$id');
    if (!imported.add('hc:$id')) {
      return HealthImport(id: 'a-$id', duplicate: 'same');
    }
    return HealthImport(id: 'a-$id');
  }

  @override
  Future<Set<String>> importedIds() async => {...imported};

  // The Strava archive, for tests: what is chosen, and how many it holds.
  ({String path, String name})? archive;
  int archiveTotal = 0;
  int archiveFails = 0;
  @override
  Future<({String path, String name})?> archivePick() async {
    calls.add('archivePick');
    return archive;
  }

  @override
  Future<({int total, int withFiles})> archiveScan(String path) async =>
      (total: archiveTotal, withFiles: archiveTotal);
  @override
  Future<ArchiveStep> archiveImport(
    String path,
    int from, {
    int count = 25,
  }) async {
    calls.add('archiveImport:$from');
    final next = (from + count).clamp(0, archiveTotal);
    final n = next - from;
    final failed = from == 0 ? archiveFails.clamp(0, n) : 0;
    return ArchiveStep(
      added: n - failed,
      already: 0,
      failed: failed,
      next: next,
      total: archiveTotal,
      problems: [
        for (var i = 0; i < failed; i++) 'Lost run: its file is missing',
      ],
    );
  }

  @override
  Future<void> archiveClose() async => calls.add('archiveClose');

  FakeBackend({this.permission = true});

  bool permission;
  LiveStatus? live;
  PendingRecovery? pendingRecovery;
  final items = <String, ActivitySummary>{};
  final calls = <String>[];
  String? importResult;
  Object? failNext;

  /// Set to make the next editActivity throw this.
  Object? failEdit;

  /// How many `saving()` polls still report true after stop(); the item appears when it hits 0.
  int savingChecks = 0;
  bool _savePending = false;
  int listCalls = 0;

  void _maybeFail() {
    final f = failNext;
    if (f != null) {
      failNext = null;
      throw f;
    }
  }

  /// Whether notifications are allowed.
  bool notifications = true;

  @override
  Future<PermissionState> permissions() async =>
      PermissionState(location: permission, notifications: notifications);

  @override
  Future<PermissionState> requestPermissions() async {
    calls.add('requestPermissions');
    return PermissionState(location: permission, notifications: notifications);
  }

  @override
  Future<void> requestNotifications() async =>
      calls.add('requestNotifications');

  /// Options passed to the last start, for tests.
  ({bool autoPause, bool cues, bool imperial})? startOptions;

  /// What [batteryRestricted] reports.
  bool? restricted = false;

  @override
  Future<bool?> batteryRestricted() async => restricted;

  @override
  Future<void> requestBatteryExemption() async {
    calls.add('requestBatteryExemption');
    restricted = false;
  }

  /// The interval steps the last start was given.
  String? startIntervals;

  /// The voice cue choices the last recording started with.
  String? startVoice;

  /// What Record's GPS tile reads; null as on a phone without the call.
  GpsState? gps;

  /// How often Record asked for the GPS tile (each ask runs GPS for half a minute).
  int gpsAsked = 0;

  @override
  Future<GpsState?> gpsState() async {
    gpsAsked++;
    return gps;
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
  }) async {
    _maybeFail();
    calls.add('start:$sport');
    startIndoor = indoor;
    startVoice = voice;
    startIntervals = intervals;
    startOptions = (autoPause: autoPause, cues: cues, imperial: imperial);
    _startedSport = sport;
    live = const LiveStatus(
      state: RunState.moving,
      distanceM: 0,
      elapsedMs: 0,
      movingMs: 0,
      points: 0,
      laps: 0,
    );
  }

  @override
  Future<void> stop() async {
    calls.add('stop');
    live = null; // like the phone: "not recording" comes before the save is written
    _savePending = true;
    savingChecks = 2;
  }

  @override
  Future<bool> saving() async {
    if (!_savePending) return false;
    if (savingChecks > 0) {
      savingChecks--;
      return true;
    }
    _savePending = false;
    items['saved-1'] = sampleSummary(name: 'Run saved from recording');
    return false;
  }

  @override
  Future<void> pause(bool paused) async {
    calls.add('pause:$paused');
    final l = live!;
    live = LiveStatus(
      state: paused ? RunState.paused : RunState.moving,
      distanceM: l.distanceM,
      elapsedMs: l.elapsedMs,
      movingMs: l.movingMs,
      points: l.points,
      laps: l.laps,
    );
  }

  @override
  Future<void> lap() async => calls.add('lap');

  @override
  Future<LiveStatus?> status() async => live;

  @override
  Future<PendingRecovery?> pending() async {
    final gate = pendingGate;
    if (gate == null) return pendingRecovery;
    // A slow answer: what was true when asked, delivered when the gate opens.
    pendingGate = null;
    final then = pendingRecovery;
    await gate;
    return then;
  }

  /// When set, the next [pending] answers late (once).
  Future<void>? pendingGate;

  /// The phone is asked to carry on a recording and it does not start.
  bool recoverFails = false;

  @override
  Future<void> recover() async {
    calls.add('recover');
    if (recoverFails) return;
    pendingRecovery = null;
    live = const LiveStatus(
      state: RunState.moving,
      distanceM: 1234,
      elapsedMs: 600000,
      movingMs: 590000,
      points: 600,
      laps: 0,
    );
  }

  @override
  Future<void> discardPending() async {
    calls.add('discardPending');
    pendingRecovery = null;
  }

  @override
  Future<String?> savePending(String? name) async {
    calls.add('savePending:${name ?? '-'}');
    _maybeFail();
    pendingRecovery = null;
    items['recovered-1'] = sampleSummary(name: name ?? 'Run (recovered)');
    return 'recovered-1';
  }

  int _startedSport = 0;

  @override
  Future<void> finishRecording() async {
    calls.add('finishRecording');
    live = null;
    pendingRecovery = PendingRecovery(
      startMs: 1767254400000,
      points: 600,
      sport: _startedSport,
      droppedBytes: 0,
    );
  }

  /// What the finish screen shows for the pending recording.
  ActivitySummary? pendingSummary;

  /// Makes the next analyzePending fail.
  Object? analyzeError;

  @override
  Future<ActivitySummary?> analyzePending() async {
    final err = analyzeError;
    if (err != null) {
      analyzeError = null;
      throw err;
    }
    _maybeFail();
    if (pendingRecovery == null) return null;
    return pendingSummary ?? sampleSummary(name: '');
  }

  @override
  Future<List<LogItem>> list() async {
    _maybeFail();
    listCalls++;
    return [for (final e in items.entries) LogItem(e.key, e.value)];
  }

  /// Medals a test sets (the core works them out on a phone).
  Map<String, dynamic> medalsAnswer = {'earned': [], 'ahead': []};

  @override
  Future<Map<String, dynamic>> medals({
    required int goal,
    required int offsetMs,
    required bool monday,
    List<List<int>> offsets = const [],
  }) async {
    medalsOffsets = offsets;
    return medalsAnswer;
  }

  /// The clock changes the last medals call sent.
  List<List<int>> medalsOffsets = const [];

  @override
  Future<ActivitySummary> get(String id) async {
    final s = items[id];
    if (s == null) throw BackendError('activity not found');
    return s;
  }

  @override
  Future<void> delete(String id) async {
    calls.add('delete:$id');
    items.remove(id);
  }

  @override
  Future<({String id, bool already})?> importFile() async {
    calls.add('import');
    _maybeFail();
    final id = importResult;
    if (id == null) return null;
    final already = items.containsKey(id);
    items[id] = sampleSummary(name: 'Imported ride', sport: 'ride');
    return (id: id, already: already);
  }

  @override
  Future<void> share(String id, String format) async =>
      calls.add('share:$id:$format');

  @override
  Future<void> shareImage(Uint8List png, String name) async =>
      calls.add('shareImage:$name');

  // The share sheet: what was prepared and delivered, and what a delivery should answer.
  ShareOutcome? deliverOutcome;
  BackendError? deliverError;
  Completer<void>? deliverGate;
  int prepareCount = 0;

  @override
  Future<ShareFile> prepareActivityFile(String id, String format) async {
    calls.add('prepareActivityFile:$id:$format');
    prepareCount++;
    return ShareFile('Morning run.$format');
  }

  @override
  Future<ShareFile> preparePicture(Uint8List png, String name) async {
    calls.add('preparePicture:$name:${png.length}');
    prepareCount++;
    return ShareFile('$name.png');
  }

  @override
  Future<ShareFile> prepareRouteFile(String id) async {
    calls.add('prepareRouteFile:$id');
    prepareCount++;
    return ShareFile('Route $id.gpx');
  }

  @override
  Future<ShareOutcome> deliver(ShareFile file, ShareAction action) async {
    calls.add('deliver:${file.name}:${action.name}');
    await deliverGate?.future;
    final e = deliverError;
    if (e != null) throw e;
    return deliverOutcome ??
        switch (action) {
          ShareAction.share || ShareAction.open => ShareOutcome.started,
          ShareAction.save => ShareOutcome.saved,
          ShareAction.photos => ShareOutcome.savedToPhotos,
          ShareAction.copy =>
            file.name.endsWith('.png')
                ? ShareOutcome.copiedPicture
                : file.name.endsWith('.fit')
                ? ShareOutcome.copiedFile
                : ShareOutcome.copiedText,
        };
  }

  int? battery = 80;
  bool awake = false;

  @override
  Future<int?> batteryPercent() async => battery;

  @override
  Future<void> keepAwake(bool on) async {
    _maybeFail();
    awake = on;
    calls.add('keepAwake:$on');
  }

  Map<String, String> prefs = {};

  @override
  Future<Map<String, String>> prefsGet() async {
    _maybeFail();
    return prefs;
  }

  /// The places list (ADR 0032), as the fake phone keeps it.
  late final places = FakePlaces(() => prefs);

  @override
  Future<Map<String, dynamic>> placesStep(
    String method, [
    Map<String, Object?> args = const {},
  ]) async {
    _maybeFail();
    return places.step(method, args);
  }

  @override
  Future<void> prefsSet(String key, String value) async {
    _maybeFail();
    prefs[key] = value;
    calls.add('prefsSet:$key:$value');
  }

  // ---- account ----
  final accountSteps = <String>[];
  Map<String, dynamic> Function(String method, Map<String, Object?> args)?
  accountHandler;
  String? savedAccount;
  String? copiedSensitive;
  bool saveTextResult = true;
  String? savedText;

  /// What the photo picker returns next (null = cancelled), and the copies "kept on the phone".
  Uint8List? pickedPhoto;
  final keptPhotos = <String, Uint8List>{};

  @override
  Future<Uint8List?> profilePhotoPick(String kind) async {
    calls.add('profilePhotoPick:$kind');
    return pickedPhoto;
  }

  /// The crops asked for, in order.
  final crops = <PhotoCrop>[];

  @override
  Future<Uint8List> profilePhotoCrop(
    Uint8List preview,
    String kind,
    PhotoCrop crop,
  ) async {
    calls.add('profilePhotoCrop:$kind');
    crops.add(crop);
    return preview;
  }

  /// Photo paths the content check finds explicit (content_checks.dart).
  final explicitPaths = <String>{};
  final violentPaths = <String>{};
  final checkedPaths = <String>[];
  final violenceCheckedPaths = <String>[];

  /// Files the check cannot read (a damaged or hand-made upload): it throws ContentUnreadable.
  final unreadablePaths = <String>{};

  /// What frames of a video show (path to "nudity" or "violence"), and each video check made:
  /// "path frames nudity violence".
  final videoFound = <String, String>{};
  final videoChecks = <String>[];

  @override
  Future<bool?> contentViolent(String path) async {
    violenceCheckedPaths.add(path);
    if (unreadablePaths.contains(path)) throw const ContentUnreadable();
    return violentPaths.contains(path);
  }

  @override
  Future<bool?> contentExplicit(String path) async {
    checkedPaths.add(path);
    if (unreadablePaths.contains(path)) throw const ContentUnreadable();
    return explicitPaths.contains(path);
  }

  @override
  Future<String?> contentVideo(
    String path, {
    required int frames,
    bool nudity = true,
    bool violence = false,
  }) async {
    videoChecks.add('$path $frames $nudity $violence');
    if (unreadablePaths.contains(path)) throw const ContentUnreadable();
    final f = videoFound[path];
    if (f == 'nudity' && nudity) return f;
    if (f == 'violence' && violence) return f;
    return null;
  }

  @override
  Future<Uint8List?> profilePhotoLoad(String owner, String kind) async =>
      keptPhotos['$owner/$kind'];

  @override
  Future<void> profilePhotoStore(
    String owner,
    String kind,
    Uint8List bytes,
  ) async => keptPhotos['$owner/$kind'] = bytes;

  @override
  Future<void> profilePhotoRemove(String owner, String kind) async {
    keptPhotos.remove('$owner/$kind');
  }

  @override
  Future<Map<String, dynamic>> accountStep(
    String method, [
    Map<String, Object?> args = const {},
  ]) async {
    _maybeFail();
    accountSteps.add(method);
    final h = accountHandler;
    if (h == null) throw BackendError('no account handler');
    return h(method, args);
  }

  bool cameraAllowed = true;
  bool cameraAllowedAfterAsking = true;

  @override
  Future<bool> cameraPermission() async => cameraAllowed;

  @override
  Future<bool> requestCameraPermission() async {
    calls.add('requestCameraPermission');
    cameraAllowed = cameraAllowedAfterAsking;
    return cameraAllowed;
  }

  String deviceNameResult = 'Test phone';

  @override
  Future<String> deviceName() async => deviceNameResult;

  // ---- passkeys ----

  bool passkeyPhone = true;

  /// The phone's next answers (JSON) to making and to using a passkey, oldest first; a failure
  /// code (for example "cancelled") to throw instead.
  final passkeyCreateAnswers = <String>[];
  final passkeyGetAnswers = <String>[];
  String? passkeyFails;

  /// The WebAuthn options each request was given, decoded.
  final passkeyRequests = <(String, Map<String, dynamic>)>[];

  @override
  Future<bool> passkeySupported() async => passkeyPhone;

  @override
  Future<String> passkeyCreate(String requestJson) =>
      _passkeyAnswer('create', requestJson, passkeyCreateAnswers);

  @override
  Future<String> passkeyGet(String requestJson) =>
      _passkeyAnswer('get', requestJson, passkeyGetAnswers);

  Future<String> _passkeyAnswer(
    String kind,
    String json,
    List<String> answers,
  ) async {
    passkeyRequests.add((kind, jsonDecode(json) as Map<String, dynamic>));
    final f = passkeyFails;
    if (f != null) throw PasskeyFailure(f);
    if (answers.isEmpty) throw PasskeyFailure('none');
    return answers.removeAt(0);
  }

  bool keyRestorable = true;
  final syncSteps = <String>[];
  Map<String, dynamic> Function(String method, Map<String, Object?> args)?
  syncHandler;

  @override
  Future<bool> accountRestoreKey() async => keyRestorable;

  @override
  Future<Map<String, dynamic>> syncStep(
    String method, [
    Map<String, Object?> args = const {},
  ]) async {
    _maybeFail();
    syncSteps.add(method);
    final h = syncHandler;
    if (h == null) throw BackendError('no sync handler');
    return h(method, args);
  }

  @override
  Future<String?> accountLoad() async => savedAccount;

  @override
  Future<void> accountSave(String json) async => savedAccount = json;

  @override
  Future<void> accountClear() async => savedAccount = null;

  @override
  Future<void> copySensitive(String text) async => copiedSensitive = text;

  /// Each time screenshot protection was turned on or off.
  final secureScreens = <bool>[];

  @override
  Future<void> secureScreen(bool on) async => secureScreens.add(on);

  @override
  Future<bool> saveText(String name, String text) async {
    savedText = text;
    return saveTextResult;
  }

  String mapsDirResult = '/maps';
  String? importMapResult;

  @override
  Future<String> mapsDir() async => mapsDirResult;

  /// Routing: tiles that are not "on the phone", and the last request.
  Set<String> routingMissing = {};
  List<(double, double)>? lastRoute;

  @override
  Future<RoutedLine> routeOnPaths(
    List<(double, double)> points,
    int sport,
  ) async {
    calls.add('routeOnPaths:$sport');
    lastRoute = points;
    final missing = [
      for (final p in points)
        if (routingMissing.contains(routingTileOf(p.$1, p.$2)))
          routingTileOf(p.$1, p.$2),
    ];
    if (missing.isNotEmpty) throw RoutingDataMissing(missing.toSet().toList());
    // A path with a bend in the middle, so a test can tell it from a straight line.
    final a = points.first, b = points.last;
    final mid = ((a.$1 + b.$1) / 2 + 0.001, (a.$2 + b.$2) / 2);
    return RoutedLine([a, mid, b], 1000, 12, elevations: const [400, 406, 412]);
  }

  String routingDirResult = '/routing';

  /// The last loop asked for: start, length, sport, direction.
  (double, double, int, int, int?)? lastLoop;

  @override
  Future<RoutedLine> loopFrom(
    double lat,
    double lon,
    int lengthM,
    int sport, {
    int? direction,
  }) async {
    calls.add('loopFrom:$lengthM:$sport');
    lastLoop = (lat, lon, lengthM, sport, direction);
    if (routingMissing.contains(routingTileOf(lat, lon))) {
      throw RoutingDataMissing([routingTileOf(lat, lon)]);
    }
    // A square loop back to the start.
    final d = lengthM / 4 / 111195;
    return RoutedLine(
      [
        (lat, lon),
        (lat + d, lon),
        (lat + d, lon + d),
        (lat, lon + d),
        (lat, lon),
      ],
      lengthM.toDouble(),
      20,
    );
  }

  @override
  Future<String> routingDir() async => routingDirResult;

  @override
  Future<String?> importMap() async {
    calls.add('importMap');
    _maybeFail();
    return importMapResult;
  }

  // ---- entering and editing activities ----

  int _activityCounter = 0;
  List<PeriodTotal> totals = const [];
  List<CalendarDay> calendarDays = const [];
  Map<int, List<PersonalRecord>> records = {};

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
    if (pool != null) distanceM = pool.distanceM;
    calls.add('addManual:$name:$sport:$durationS:${distanceM ?? 'none'}');
    _maybeFail();
    final id = 'manual-${++_activityCounter}';
    items[id] = ActivitySummary(
      pool: pool,
      variant: pool == null ? '' : 'pool',
      name: name,
      sport: sportKeys[sport],
      startMs: startMs,
      pointCount: 2,
      distanceM: distanceM ?? 0,
      elapsedS: durationS.toDouble(),
      movingS: durationS.toDouble(),
      elevationGainM: 0,
      elevationLossM: 0,
      avgHr: null,
      maxHr: null,
      avgPower: null,
      distanceSource: distanceM == null ? 'none' : 'manual',
      splitsKm: const [],
      records: const [],
      quality: const [],
      track: const [],
      charts: const Charts(),
      manual: true,
      notes: notes,
    );
    return id;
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
    calls.add(
      'editActivity:$id:${name ?? '-'}:${notes ?? '-'}:${sport ?? '-'}${effort == null ? '' : ':effort$effort'}${variant == null ? '' : ':variant$variant'}',
    );
    _maybeFail();
    final fe = failEdit;
    if (fe != null) {
      failEdit = null;
      throw fe;
    }
    final s = items[id];
    if (s == null) throw BackendError('activity not found');
    items[id] = s.copyWith(
      name: name,
      notes: notes,
      sport: sport == null ? null : sportKeys[sport],
      effort: effort,
      // As in core: a new sport drops the old kind, then the given kind is set.
      variant:
          variant ?? (sport != null && sportKeys[sport] != s.sport ? '' : null),
    );
  }

  @override
  Future<ActivitySummary> trimPreview(String id, int startMs, int endMs) async {
    calls.add('trimPreview:$id:$startMs:$endMs');
    _maybeFail();
    final s = items[id] ?? (throw BackendError('activity not found'));
    final secs = (endMs - startMs) / 1000;
    return sampleSummary(
      name: s.name,
      distanceM: secs * 3.0,
    ).copyWith(elapsedS: secs, movingS: secs);
  }

  @override
  Future<void> trim(String id, int startMs, int endMs) async {
    calls.add('trim:$id:$startMs:$endMs');
    _maybeFail();
    final secs = (endMs - startMs) / 1000;
    items[id] = (items[id] ?? (throw BackendError('activity not found')))
        .copyWith(elapsedS: secs, movingS: secs);
  }

  @override
  Future<List<String>> split(String id, int atMs) async {
    calls.add('split:$id:$atMs');
    _maybeFail();
    final s = items.remove(id) ?? (throw BackendError('activity not found'));
    final a = 'split-${++_activityCounter}', b = 'split-${++_activityCounter}';
    items[a] = s.copyWith(name: '${s.name} (part 1)');
    items[b] = s.copyWith(name: '${s.name} (part 2)');
    return [a, b];
  }

  @override
  Future<String> merge(String a, String b) async {
    calls.add('merge:$a:$b');
    _maybeFail();
    final x = items.remove(a) ?? (throw BackendError('activity not found'));
    items.remove(b);
    final id = 'merged-${++_activityCounter}';
    items[id] = x;
    return id;
  }

  // ---- logbook ----

  @override
  Future<List<PeriodTotal>> logTotals(String period, {int? sport}) async {
    calls.add('logTotals:$period:${sport ?? 'all'}');
    _maybeFail();
    return totals;
  }

  @override
  Future<List<CalendarDay>> logCalendar(int year, int month) async {
    calls.add('logCalendar:$year:$month');
    _maybeFail();
    return calendarDays;
  }

  @override
  Future<List<PersonalRecord>> logRecords(int sport) async {
    calls.add('logRecords:$sport');
    _maybeFail();
    return records[sport] ?? const [];
  }

  // ---- Bluetooth heart-rate strap ----

  bool btPermission = true;
  bool btPermissionAfterRequest = true;
  List<HrDevice> hrDevices = const [];
  HrStatus hr = HrStatus.none;
  HrDevice? hrSavedDevice;

  @override
  Future<bool> hrPermission() async => btPermission;

  /// The step counter's permission, and what asking for it gives.
  bool stepsAllowed = false;
  bool stepsAllowedAfterRequest = true;

  /// Whether the phone has a step counter (a tablet may not).
  bool stepCounter = true;

  @override
  Future<bool> stepsPermission() async => stepsAllowed && stepCounter;

  @override
  Future<bool> stepsRequestPermission() async {
    calls.add('stepsRequestPermission');
    if (!stepCounter) return false;
    stepsAllowed = stepsAllowedAfterRequest;
    return stepsAllowed;
  }

  @override
  Future<bool> indoorPermission() async => stepsAllowed;

  @override
  Future<bool> indoorRequestPermission() async {
    calls.add('indoorRequestPermission');
    stepsAllowed = stepsAllowedAfterRequest;
    return stepsAllowed;
  }

  @override
  Future<bool> hrRequestPermission() async {
    calls.add('hrRequestPermission');
    btPermission = btPermissionAfterRequest;
    return btPermission;
  }

  @override
  Future<List<HrDevice>> hrScan() async {
    calls.add('hrScan');
    _maybeFail();
    return hrDevices;
  }

  @override
  Future<void> hrConnect(String address, String name) async {
    calls.add('hrConnect:$address:$name');
    _maybeFail();
    hr = HrStatus('connected', name, 71);
    hrSavedDevice = HrDevice(name, address, -50);
  }

  @override
  Future<void> hrDisconnect() async {
    calls.add('hrDisconnect');
    hr = HrStatus.none;
  }

  @override
  Future<HrStatus> hrStatus() async {
    _maybeFail();
    return hr;
  }

  @override
  Future<HrDevice?> hrSaved() async => hrSavedDevice;

  // Saving to Health Connect: the choice, and what Health Connect allows after asking.
  HealthWrite healthWrite = const HealthWrite();
  bool healthWriteAllowOnRequest = true;
  bool healthRouteAllowOnRequest = true;
  @override
  Future<HealthWrite> healthWriteSettings() async => healthWrite;
  @override
  Future<void> healthWriteSet({required bool on, required bool route}) async {
    calls.add('healthWriteSet:$on:$route');
    healthWrite = HealthWrite(
      on: on,
      route: on && route,
      allowed: healthWrite.allowed,
      routeAllowed: healthWrite.routeAllowed,
    );
  }

  @override
  Future<void> healthWriteRequest({required bool route}) async {
    calls.add('healthWriteRequest:$route');
    healthWrite = HealthWrite(
      on: healthWrite.on,
      route: healthWrite.route,
      allowed: healthWrite.allowed || healthWriteAllowOnRequest,
      routeAllowed:
          healthWrite.routeAllowed || (route && healthRouteAllowOnRequest),
    );
  }

  Uint8List? hcIcon;
  @override
  Future<Uint8List?> healthConnectIcon() async => hcIcon;

  bool? startIndoor;
  double indoorFactor = 1.1;
  bool strideLearned = false;
  // Strength workouts (Stage 5).
  List<Exercise> library = const [
    Exercise(
      id: 'barbell_bench_press',
      name: 'Barbell bench press',
      aliases: ['Bench press'],
      category: 'chest',
      kind: 'weight_reps',
      primary: ['chest'],
      secondary: ['triceps', 'front_shoulders'],
      equipment: 'barbell',
      restS: 120,
      how: ['Lie on the bench.', 'Press the bar up.'],
    ),
    Exercise(
      id: 'dumbbell_bench_press',
      name: 'Dumbbell bench press',
      category: 'chest',
      kind: 'weight_reps',
      primary: ['chest'],
      equipment: 'dumbbell',
      restS: 120,
    ),
    Exercise(
      id: 'pull_up',
      name: 'Pull-up',
      category: 'bodyweight',
      kind: 'weight_reps',
      primary: ['lats'],
      secondary: ['biceps'],
      equipment: 'pull_up_bar',
    ),
    Exercise(
      id: 'plank',
      name: 'Plank',
      category: 'core',
      kind: 'time',
      primary: ['abs'],
      equipment: 'bodyweight',
      restS: 60,
    ),
  ];
  WorkoutLog? workout;
  final List<WorkoutLog> workoutWrites = [];
  Map<String, List<WorkoutSet>> lastSets = {};
  ExerciseHistory history = const ExerciseHistory(
    sessions: [],
    bests: ExerciseBests(),
  );
  List<WorkoutRecord> workoutRecordList = const [];
  final Map<String, WorkoutLog?> savedWorkouts = {};

  @override
  Future<List<Exercise>> exerciseLibrary() async => library;

  @override
  Future<void> setWorkout(WorkoutLog log) async {
    calls.add('workout_set');
    workout = log;
    workoutWrites.add(log);
  }

  @override
  Future<WorkoutLog?> currentWorkout() async => workout;

  @override
  Future<Map<String, List<WorkoutSet>>> workoutLast(
    List<String> exercises,
  ) async => {
    for (final e in exercises)
      if (lastSets[e] != null) e: lastSets[e]!,
  };

  List<ExerciseSummary> exercisesDone = const [];

  @override
  Future<List<ExerciseSummary>> exerciseSummary() async => exercisesDone;

  @override
  Future<ExerciseHistory> exerciseHistory(String exercise) async => history;

  @override
  Future<List<WorkoutRecord>> workoutRecords(String id) async =>
      workoutRecordList;

  /// Strength routines and own exercises by store id.
  final Map<String, Map<String, dynamic>> strengthStore = {};

  @override
  Future<List<(String, Map<String, dynamic>)>> strengthList() async => [
    for (final e in strengthStore.entries) (e.key, e.value),
  ];

  @override
  Future<void> strengthPut(String id, Map<String, dynamic> item) async {
    calls.add('strength_put');
    strengthStore[id] = item;
  }

  @override
  Future<void> strengthDelete(String id) async {
    calls.add('strength_delete');
    strengthStore.remove(id);
  }

  @override
  Future<void> setActivityWorkout(String id, WorkoutLog? log) async {
    calls.add('activity_workout:$id');
    savedWorkouts[id] = log;
  }

  @override
  Future<double> setIndoorDistance(String id, double metres) async {
    _maybeFail();
    calls.add('setIndoorDistance:$id:${metres.round()}');
    return indoorFactor;
  }

  @override
  Future<bool> learnStride(int startMs, double factor) async {
    calls.add('learnStride:$startMs');
    return strideLearned;
  }

  // ---- every sensor kind ----
  List<FoundSensor> sensorsNearby = const [];
  final List<PairedSensor> sensorsPaired = [];
  @override
  Future<List<FoundSensor>> sensorsScan() async {
    calls.add('sensorsScan');
    _maybeFail();
    return sensorsNearby;
  }

  @override
  Future<void> sensorsConnect(FoundSensor s) async {
    calls.add('sensorsConnect:${s.name}');
    // Paired before: connecting again, in the same place.
    final at = sensorsPaired.indexWhere((p) => p.address == s.address);
    if (at >= 0) {
      sensorsPaired[at] = PairedSensor(
        s.name,
        s.address,
        s.kinds,
        'connecting',
        const {},
      );
      return;
    }
    sensorsPaired.add(
      PairedSensor(s.name, s.address, s.kinds, 'connecting', const {}),
    );
  }

  @override
  Future<List<PairedSensor>> sensorsStatus() async => [...sensorsPaired];

  /// Times the phone was cleared.
  int erased = 0;

  /// The home-screen icon last asked for: an accent's name, or null for the default.
  String? appIcon;

  @override
  Future<void> setAppIcon(String? accent) async {
    calls.add('setAppIcon:$accent');
    appIcon = accent;
  }

  @override
  Future<void> erasePhone() async {
    calls.add('erasePhone');
    final e = eraseError;
    if (e != null) throw e;
    erased++;
  }

  /// Set to make clearing the phone fail.
  BackendError? eraseError;

  /// When the app was installed; now unless a test says otherwise.
  int? installedAt;

  @override
  Future<int> installedAtMs() async =>
      installedAt ?? DateTime.now().millisecondsSinceEpoch;

  @override
  Future<void> sensorsForget(String address) async {
    calls.add('sensorsForget:$address');
    sensorsPaired.removeWhere((s) => s.address == address);
  }

  // ---- routes ----

  final routeItems = <String, RouteSummary>{};
  String? importRouteResult;
  PhoneLocation? location;
  Object? locationError;
  int _routeCounter = 0;

  @override
  Future<List<RouteItem>> routes() async {
    _maybeFail();
    return [for (final e in routeItems.entries) RouteItem(e.key, e.value)];
  }

  @override
  Future<RouteDetail> route(String id) async {
    final s = routeItems[id];
    if (s == null) throw BackendError('route not found');
    return RouteDetail(s, s.shape, [for (final _ in s.shape) null]);
  }

  /// The heights the last saved route came with.
  List<double?>? savedElevations;

  @override
  Future<String> saveRoute(
    String name,
    int sport,
    List<(double, double)> points, {
    List<double?>? elevations,
  }) async {
    calls.add('saveRoute:$name:$sport:${points.length}');
    savedElevations = elevations;
    _maybeFail();
    final id = 'route-${++_routeCounter}';
    routeItems[id] = sampleRoute(
      name: name,
      sport: sportKeys[sport],
      shape: points,
    );
    return id;
  }

  @override
  Future<String> routeFromActivity(String activityId, String name) async {
    calls.add('routeFromActivity:$activityId:$name');
    _maybeFail();
    final id = 'route-${++_routeCounter}';
    routeItems[id] = sampleRoute(name: name, source: RouteSource.fromActivity);
    return id;
  }

  @override
  Future<String?> importRoute() async {
    calls.add('importRoute');
    _maybeFail();
    final id = importRouteResult;
    if (id != null) {
      routeItems[id] = sampleRoute(
        name: 'Imported hill route',
        source: RouteSource.imported,
      );
    }
    return id;
  }

  @override
  Future<void> deleteRoute(String id) async {
    calls.add('deleteRoute:$id');
    routeItems.remove(id);
  }

  @override
  Future<void> shareRoute(String id) async => calls.add('shareRoute:$id');

  /// Whether the phone is on Wi-Fi (or another connection that is not metered).
  bool unmetered = true;

  @override
  Future<bool> networkUnmetered() async => unmetered;

  /// What a fresh fix finds; null means none arrives.
  PhoneLocation? freshFix;
  int freshAsks = 0;

  @override
  Future<PhoneLocation?> freshLocation() async {
    freshAsks++;
    final e = locationError;
    if (e != null) throw e;
    return freshFix ?? location;
  }

  @override
  Future<PhoneLocation?> lastLocation() async {
    calls.add('lastLocation');
    final e = locationError;
    if (e != null) throw e;
    return location;
  }
}

RouteSummary sampleRoute({
  String name = 'Lake loop',
  String sport = 'run',
  double distanceM = 5200,
  double? ascentM = 40,
  Difficulty difficulty = Difficulty.moderate,
  RouteSource source = RouteSource.drawn,
  List<(double, double)>? shape,
  double lat = 47.0,
  double lon = 8.0,
  int createdMs = 1767254400000,
}) {
  final pts =
      shape ??
      [for (var i = 0; i < 30; i++) (lat + i * 0.0003, lon + (i % 6) * 0.0002)];
  var minLat = 90.0, minLon = 180.0, maxLat = -90.0, maxLon = -180.0;
  for (final (la, lo) in pts) {
    if (la < minLat) minLat = la;
    if (la > maxLat) maxLat = la;
    if (lo < minLon) minLon = lo;
    if (lo > maxLon) maxLon = lo;
  }
  return RouteSummary(
    name: name,
    sport: sport,
    source: source,
    createdMs: createdMs,
    pointCount: pts.length,
    distanceM: distanceM,
    ascentM: ascentM,
    descentM: ascentM,
    estTimeS: distanceM / 1000 * 360,
    difficulty: difficulty,
    minLat: minLat,
    minLon: minLon,
    maxLat: maxLat,
    maxLon: maxLon,
    shape: pts,
  );
}

/// A core error as it reaches Dart on the phone: the code is in [BackendError.detail] and the
/// message is the plain sentence `plainError` makes of it (backend.dart). Tests that build
/// `BackendError(code)` directly hide code checks that read the message.
BackendError coreError(String code) =>
    BackendError(plainError('core', code), detail: code);

