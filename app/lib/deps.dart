import 'route_follow.dart' show FollowedRoute;
import 'personal_bests.dart';

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'account_service.dart';
import 'backend.dart';
import 'content_checks.dart';
import 'design/wp_scanner.dart';
import 'sync_service.dart';
import 'diagnostics.dart';
import 'models.dart';
import 'format.dart';
import 'map_regions.dart';
import 'profile_service.dart';
import 'design/wp_haptics.dart';
import 'map_downloader.dart';
import 'medals.dart';
import 'map_store.dart';
import 'stored_tiles.dart';
import 'world_tiles.dart';
import 'progress.dart';
import 'post_media.dart';
import 'phone_link.dart';
import 'post_queue.dart';
import 'widget_snapshot.dart';
import 'training_load.dart' show HeartZones, MaxHrSource;
import 'calories.dart' show BodyInfo;
import 'privacy_zones.dart';
import 'social_service.dart';
import 'workout_controller.dart';
import 'strength_items.dart';

/// The installed offline map regions. Screens listen to it and update when a map is added or removed.
class MapRegions extends ChangeNotifier {
  MapRegions(
    this._backend, {
    Future<List<MapRegion>> Function(String dir)? scan,
    Future<void> Function(String path)? remove,
  }) : _scan = scan ?? scanRegions,
       _remove = remove ?? ((p) async => File(p).delete());

  final Backend _backend;
  final Future<List<MapRegion>> Function(String dir) _scan;
  final Future<void> Function(String path) _remove;

  List<MapRegion> regions = const [];
  bool loaded = false;

  Future<void> refresh() async {
    try {
      final dir = await _backend.mapsDir();
      regions = dir.isEmpty ? const [] : await _scan(dir);
    } on BackendError {
      regions = const [];
    }
    loaded = true;
    notifyListeners();
  }

  Future<void> delete(MapRegion r) async {
    await _remove(r.path);
    await refresh();
  }
}

/// Things every screen needs. Passed explicitly (no global state) so tests can swap the backend.
class AppDeps {
  AppDeps({
    required this.backend,
    Settings? settings,
    MapRegions? maps,
    AccountService? account,
    SyncService? sync,
    ProfileService? profile,
    SocialService? social,
    ClubService? clubs,
    LiveShareService? live,
    ScannerBuilder? scanner,
    this._mapFetch,
    this._routingFetch,
    this.serverBase,
    this._mapPause,
    this._mapValidate,
    MediaNative? mediaNative,
    this.mediaHttp,
    PhoneLink? phone,
  }) : phone = phone ?? NoPhoneLink(),
       mediaNative = mediaNative ?? NoMedia(),
       scanner = scanner ?? WpScannerView.build,
       profile = profile ?? NoProfileService(),
       social = social ?? NoSocialService(),
       clubs = clubs ?? NoClubService(),
       live = live ?? NoLiveShare(),
       settings = settings ?? Settings(),
       maps = maps ?? MapRegions(backend),
       account = account ?? NoAccountService(),
       sync = sync ?? NoSyncService() {
    // The Haptics setting switches the design layer's feedback on and off.
    this.settings.onHaptics = (on) => WpHaptics.enabled = on;
    final s = this.social;
    if (s is ServerSocialService) {
      s.extras = extras;
      s.privacy = privacy;
      s.heartRatePublic = () => this.settings.heartRatePublic == true;
    }
    final sy = this.sync;
    if (sy is ServerSyncService) {
      sy.settings = this.settings;
      sy.onPlacesPulled = privacy.markPulled;
    }
    // A share first brings the places list up to date, and sends it when an area was made for
    // it (ADR 0032, point 12): true only when a backup run started and finished without a problem.
    privacy.pull = () async {
      final a = this.account;
      if (!this.sync.available || a.session == null || !a.canSync) return false;
      final before = this.sync.lastSynced;
      await this.sync.syncNow();
      return this.sync.lastSynced != before &&
          this.sync.problem == null &&
          this.sync.placesCurrent;
    };
    privacy.backupCopyBroken = () => this.sync.placesBroken;
    final pr = this.profile;
    if (pr is ServerProfileService) pr.photoCheck = _checkProfilePhoto;
    postQueue.onSent = () => logRevision.value++;
    postQueue.extras = extras;
  }

  /// Someone else's profile photo or cover, checked on this phone like a post photo (H5): the
  /// bytes go to a short-lived file in the app's cache for the check, then the file is removed.
  Future<bool> _checkProfilePhoto(String key, Uint8List bytes) async {
    final dir = (await mediaNative.dirs()).cache;
    if (dir.isEmpty) return false; // no files on this platform (tests): shown as before
    final f = File('$dir/face-${key.hashCode.toUnsigned(32)}-${bytes.length}');
    try {
      await f.writeAsBytes(bytes, flush: true);
      return await contentChecks.explicit('face:$key', f.path);
    } on FileSystemException {
      return false;
    } finally {
      unawaited(f.delete().then((_) {}, onError: (Object _) {}));
    }
  }

  /// Home-screen widgets, news notifications while closed, and being opened from them.
  final PhoneLink phone;

  /// Strength routines and your own exercises (Stage 5): sealed items, backed up and synced.
  late final StrengthItems strength = StrengthItems(backend)
    ..onLocalChange = _localChange;

  /// The strength workout being recorded (Stage 5).
  late final WorkoutController workout = WorkoutController(
    backend,
    phone: phone,
  );

  /// The phone's photo picker and media tools, and moving sealed media to the server.
  final MediaNative mediaNative;
  final MediaHttp? mediaHttp;

  /// Photos and videos from posts, opened on this phone.
  late final MediaCache mediaCache = MediaCache(
    backend: backend,
    native: mediaNative,
    http: mediaHttp,
    token: () => account.session?.token,
    pass: (id) => social.mediaPass(id),
  );

  /// The automatic check for explicit photos opened from posts (content_checks.dart).
  late final ContentChecks contentChecks = ContentChecks(backend);

  /// Photos, videos and Route and map choices of your activities.
  late final ExtrasStore extras = ExtrasStore(backend);

  /// Your privacy zones and how far starts and ends are hidden.
  late final PrivacyStore privacy = PrivacyStore(
    backend,
    account: () => account.session?.accountId,
  );

  /// Posts of words and photos waiting to be sent.
  late final PostQueue postQueue = PostQueue(
    backend,
    social,
    account: () => account.session?.accountId,
  );

  /// People you blocked while the app is open: hidden at once everywhere, before the server's
  /// own lists catch up.
  final ValueNotifier<Set<String>> blockedNow = ValueNotifier<Set<String>>(
    const {},
  );

  /// Sound for videos in the Feed (off until you turn it on).
  final ValueNotifier<bool> feedSound = ValueNotifier<bool>(false);

  final Backend backend;

  /// Sign-in. Does nothing, and its screens are hidden, when the app has no server address.
  final AccountService account;

  /// Builds the camera view that reads a pairing code. Tests pass a stand-in.
  final ScannerBuilder scanner;

  /// Encrypted backup to the server. Does nothing without a server and a signed-in account.
  final SyncService sync;

  /// Your public or private profile, finding people and following. Hidden without a server.
  final ProfileService profile;

  /// Sharing, the Feed from people you follow, cheers, comments and alerts. Hidden without a
  /// server or while signed out.
  final SocialService social;

  /// Clubs, events, challenges and segments. Hidden without a server or while signed out.
  final ClubService clubs;

  /// Live share while you record (docs/adr/0009-live-share.md).
  final LiveShareService live;
  final Settings settings;
  final MapRegions maps;

  /// The server this build talks to, or null for a build without one.
  final Uri? serverBase;

  /// Maps from the server: the whole world, Terrain and Satellite. A server that gives maps to
  /// anyone is asked with no account, signed in or not (ADR 0013); an older one only while
  /// signed in, with the account, once its manifest said so. Until the manifest is read, none.
  OnlineMaps? get onlineMaps {
    final b = serverBase;
    if (b == null) return null;
    if (account.mapsOpen) return OnlineMaps(b);
    final s = account.session;
    return s == null || !account.mapsNeedAccount ? null : OnlineMaps(b, token: s.token);
  }

  /// Downloads the map squares you need from your server, by itself.
  late final MapDownloader autoMaps = MapDownloader(
    backend: backend,
    account: account,
    maps: maps,
    settings: settings,
    fetch: _mapFetch,
    routingFetch: _routingFetch,
    triggers: Listenable.merge([account, logRevision]),
    pause: _mapPause,
    validate: _mapValidate,
    store: mapStore,
    pictures: () {
      final o = onlineMaps;
      return o == null ? null : httpPictureFetch(o);
    },
  );

  /// Terrain and Satellite pictures on this phone, and the areas every offline map belongs to.
  late final MapStore mapStore = MapStore(dir: backend.mapsDir);
  final MapFetch? _mapFetch;
  final MapFetch? _routingFetch;
  final Future<void> Function(Duration)? _mapPause;
  final Future<bool> Function(File)? _mapValidate;

  /// Your Progress goals, kept on the phone.
  late final GoalStore goals = GoalStore(backend);

  /// Medals worked out on this phone (phase F1). A challenge seen completed is its moment too.
  late final MedalsService medals = (() {
    final m = MedalsService(backend, goalOf: () => settings.streakTarget);
    clubs.onChallengeDone = () => unawaited(m.checkNew());
    return m;
  })();

  /// True when Waypoint's data on this phone was cleared (Delete data on this phone, or Android's
  /// Clear storage) and this is the first start since: the app opens on ClearedWelcomePage.
  final ValueNotifier<bool> phoneCleared = ValueNotifier<bool>(false);

  /// Set once the cleared welcome was shown, so it shows once.
  static const clearedSeenKey = 'cleared.seen';

  /// Says the cleared welcome was seen.
  void clearedSeen() {
    phoneCleared.value = false;
    backend
        .prefsSet(clearedSeenKey, '1')
        .then<void>(
          (_) {},
          onError: (Object e) => AppLog.add('cleared seen', e),
        );
  }

  /// No saved settings at all: a new install, or a phone whose Waypoint data was cleared. Cleared
  /// when the app was installed a while ago and nothing else is here either (no sign-in, no
  /// activities); someone updating from an old version always has one of those.
  Future<void> _checkCleared() async {
    try {
      final installed = await backend.installedAtMs();
      final age = DateTime.now().millisecondsSinceEpoch - installed;
      if (age < const Duration(minutes: 15).inMilliseconds) return;
      await accountRestored;
      if (account.session != null) return;
      if ((await logItems()).isNotEmpty) return;
      phoneCleared.value = true;
    } on Object catch (e) {
      AppLog.add('cleared check', e);
    }
  }

  /// A plain-words message shown on the You screen when a setting could not be read or saved.
  final ValueNotifier<String?> settingsNotice = ValueNotifier<String?>(null);

  /// Brings your profile, follower key and counts up to date. Opening the Feed or You tab calls
  /// this, so a new follower is sent the key to your posts soon after, not only at start. Failures
  /// are logged and never shown: the screens still work from what they have.
  void refreshSocial() {
    if (!profile.available || account.session == null) return;
    profile.refresh().then<void>(
      (_) {},
      onError: (Object e) => AppLog.add('refresh on open', e),
    );
  }

  /// Loads saved settings and starts saving changes. Called once at start.
  Future<void> init() async {
    try {
      final saved = await backend.prefsGet();
      settings.restore(saved);
      if (saved.isEmpty) unawaited(_checkCleared());
    } on BackendError catch (e) {
      AppLog.add('settings restore', e);
      settingsNotice.value =
          'Your saved settings could not be read, so the defaults are used.';
    }
    unawaited(_startStrength());
    // Privacy zones are read now, so nothing is shared before they are known (shares also wait).
    unawaited(privacy.ready());
    // Loads the saved sign-in and checks it with the server; the app does not wait for that.
    unawaited(_startAccount());
    // Areas unused for 30 days go, and the maps stay under the limit you set.
    unawaited(autoMaps.tidy());
    logRevision.addListener(_localChange);
    logRevision.addListener(_logChanged);
    settings.addListener(_bodyMaybeChanged);
    unawaited(refreshZones());
    routesRevision.addListener(_localChange);
    sync.onDataChanged = _syncedChange;
    account.addListener(_accountChanged);
    if (phone.active) {
      // Widgets follow every save, edit, delete and sync, a change of units or goals.
      logRevision.addListener(_widgetsSoon);
      settings.addListener(_widgetsSoon);
      goals.addListener(_widgetsSoon);
      _widgetsSoon();
      // The home-screen icon follows "App icon in your colour" and the accent (ADR 0020).
      settings.addListener(_appIconChanged);
      _appIconChanged();
    }
    settings.persist = (k, v) async {
      try {
        await backend.prefsSet(k, v);
      } on BackendError catch (e) {
        AppLog.add('settings save', e);
        settingsNotice.value = 'That setting could not be saved. It goes back to the old value when the app restarts.';
      }
    };
  }

  /// The icon this run last asked for: an accent's name, null for black on white, or '' when
  /// not asked yet. Android ignores a request for the icon it already shows (AppIcon.kt).
  String? _appIcon = '';

  void _appIconChanged() {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    final want = settings.iconAccent ? settings.accent.name : null;
    if (want == _appIcon) return;
    _appIcon = want;
    backend
        .setAppIcon(want)
        .then<void>((_) {}, onError: (Object e) => AppLog.add('app icon', e));
  }

  bool _couldSync = false;
  bool _fromSync = false;

  /// Something was saved, edited or deleted on this phone: back it up soon.
  void _localChange() {
    if (!_fromSync) {
      sync.changed();
      // A save here may have earned a medal: the moment shows once.
      unawaited(medals.checkNew());
    }
  }

  /// A sync changed what is on this phone: refresh the lists, but do not start another sync.
  void _syncedChange() {
    _fromSync = true;
    logRevision.value++;
    routesRevision.value++;
    _fromSync = false;
    unawaited(strength.load());
  }

  /// Reads routines and own exercises, and moves any the first Stage 5 builds kept in settings
  /// into the store (then clears them there).
  Future<void> _startStrength() async {
    await strength.load();
    final moved = await strength.adopt(
      settings.legacyRoutines,
      settings.legacyOwnExercises,
    );
    if (moved) settings.clearLegacyStrength();
  }

  final _accountRestored = Completer<void>();

  /// Done once the saved sign-in has been read at start (signed in or not).
  Future<void> get accountRestored => _accountRestored.future;
  bool get accountRestoredDone => _accountRestored.isCompleted;

  Future<void> _startAccount() async {
    try {
      await account.restore();
    } finally {
      if (!_accountRestored.isCompleted) _accountRestored.complete();
    }
    _signedIn = account.session != null;
    _news();
    await sync.restore();
    _couldSync = account.canSync;
    if (_couldSync) await sync.syncNow();
  }

  /// A login (or the key coming back) starts a sync; signing out stops being able to.
  String? _notedAccount;

  bool _signedIn = false;

  void _accountChanged() {
    if (account.session == null) {
      profile.clear();
      // Signed out: photos and videos opened from other people's posts go from the phone.
      if (_signedIn) unawaited(mediaCache.clear());
    }
    _signedIn = account.session != null;
    // Whose the phone's items are, noted at once, before anything is made (review C2).
    final id = account.session?.accountId;
    if (id != null && id != _notedAccount) {
      _notedAccount = id;
      unawaited(sync.noteAccount(id));
    }
    _news();
    final can = account.canSync;
    if (can && !_couldSync) {
      unawaited(sync.syncNow());
      // Just signed in: the phone joins the account ledger now, while the server still
      // co-signs (ledger_join.dart), rather than when Feed or You is next opened.
      if (account.freshSignIn) refreshSocial();
    }
    _couldSync = can;
  }

  bool? _newsOn;

  /// Checking for news while the app is closed: on while signed in, off after signing out.
  void _news() {
    if (!phone.active) return;
    final on = account.session != null && serverBase != null;
    if (on == _newsOn) return;
    final signedOut = _newsOn == true && !on;
    _newsOn = on;
    unawaited(phone.news(on: on, server: serverBase, forget: signedOut));
  }

  /// Your three heart-rate zones (training_load.dart), worked out from your body details and your
  /// log; the activity page and its charts colour heart rate with them. Updated after every
  /// change to either.
  final ValueNotifier<HeartZones> heartZones = ValueNotifier<HeartZones>(
    const HeartZones(maxHr: 190, source: MaxHrSource.standard),
  );
  BodyInfo? _zonesBody;
  int _zonesRun = 0;

  /// Your body details changed (not just any setting): the zones follow.
  void _bodyMaybeChanged() {
    final b = settings.body;
    if (_zonesBody != null &&
        b.maxHr == _zonesBody!.maxHr &&
        b.restingHr == _zonesBody!.restingHr &&
        b.birthYear == _zonesBody!.birthYear) {
      return;
    }
    unawaited(refreshZones());
  }

  void _logChanged() => unawaited(refreshZones());

  /// Works out your zones again from your body details and your log. A later call wins.
  Future<void> refreshZones() async {
    final run = ++_zonesRun;
    _zonesBody = settings.body;
    try {
      final items = await logItems();
      if (run != _zonesRun) return;
      heartZones.value = HeartZones.of(settings.body, [
        for (final i in items) i.summary,
      ], DateTime.now());
    } on Object catch (e) {
      AppLog.add('heart zones', e);
    }
  }

  Timer? _widgetTimer;

  /// Redraws the home-screen widgets a moment after a change (many changes, one redraw).
  void _widgetsSoon() {
    _widgetTimer?.cancel();
    _widgetTimer = Timer(
      const Duration(seconds: 1),
      () => unawaited(refreshWidgets()),
    );
  }

  /// Works out what the home-screen widgets show and hands it to them.
  Future<void> refreshWidgets() async {
    try {
      if (!goals.loaded) await goals.load();
      final items = await logItems();
      await phone.saveWidgets(
        widgetSnapshot(
          items: items,
          goals: goals.goals,
          imperial: settings.imperial,
          recentSports: settings.recentSports,
          accent: settings.accent,
          streakTarget: settings.streakTarget,
          body: settings.body,
          now: DateTime.now(),
        ),
      );
    } on Object catch (e) {
      AppLog.add('widgets', e);
    }
  }

  /// True while a full-screen task (recording, finishing) needs the whole screen; the shell
  /// then hides the tab bar and rail.
  final ValueNotifier<bool> immersive = ValueNotifier<bool>(false);

  /// Incremented when Finish is pressed in the recording notification: the Record screen
  /// finishes the recording as if Finish were held, and shows the Save screen.
  final ValueNotifier<int> finishAsked = ValueNotifier<int>(0);

  /// Opens a place in the app by the same names the widgets use ("log", "progress"); set by the shell.
  void Function(String target)? openTab;

  /// The saved route chosen to follow in the next recording (null: a free recording). Cleared
  /// when a recording ends.
  /// The next turn on the followed route when it is near ("Left in 150 m"), for the map chip.
  final ValueNotifier<String?> routeTurn = ValueNotifier(null);

  final ValueNotifier<FollowedRoute?> followRoute =
      ValueNotifier<FollowedRoute?>(null);

  /// Set to a sport code when a widget asks to start recording at once; the Record screen starts
  /// it and sets this back to null.
  final ValueNotifier<int?> startAsked = ValueNotifier<int?>(null);

  /// Asks the Log to show a view (0 activities, 1 Progress, 2 Records), for example when a
  /// widget opens the app. The Log sets it back to null.
  final ValueNotifier<int?> logView = ValueNotifier<int?>(null);

  /// Incremented whenever the list of saved activities changes.
  final ValueNotifier<int> logRevision = ValueNotifier<int>(0);

  /// The Feed tab or the Log tab was opened: that tab refreshes itself. Not a change to the log,
  /// so nothing else reloads, nothing is backed up and the widgets are left alone.
  final ValueNotifier<int> feedOpened = ValueNotifier<int>(0);
  final ValueNotifier<int> logOpened = ValueNotifier<int>(0);

  Future<List<LogItem>>? _logReading;
  int _logReadingRev = -1;

  /// The whole log. A save or a sync makes several screens reload at once; they share one read
  /// while it is under way. Each gets its own list, so sorting one changes no other.
  Future<List<LogItem>> logItems() {
    final f = _logReading;
    if (f != null && _logReadingRev == logRevision.value) {
      return f.then(List<LogItem>.of);
    }
    _logReadingRev = logRevision.value;
    final next = backend.list();
    _logReading = next;
    void done() {
      if (identical(_logReading, next)) _logReading = null;
    }

    unawaited(next.then((_) => done(), onError: (Object _) => done()));
    // Which activities hold a personal best, for the trophies on the Feed and in the Log.
    unawaited(next.then(PersonalBests.update, onError: (Object _) {}));
    return next.then(List<LogItem>.of);
  }

  /// Incremented whenever the list of saved routes changes.
  final ValueNotifier<int> routesRevision = ValueNotifier<int>(0);
}
