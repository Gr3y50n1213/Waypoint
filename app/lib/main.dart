import 'health_consent.dart';
import 'privacy_policy_page.dart';

import 'dart:async';
import 'dart:io' show HttpClient;
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/foundation.dart'
    show LicenseEntryWithLineBreaks, LicenseRegistry;
import 'package:flutter/services.dart'
    show
        DeviceOrientation,
        SystemChrome,
        SystemUiMode,
        SystemUiOverlayStyle,
        rootBundle;
import 'package:material_ui/material_ui.dart';

import 'adaptive.dart';
import 'backend.dart';
import 'account_service.dart';
import 'ledger_join.dart';
import 'private_follows.dart';
import 'erase_phone.dart';
import 'deps.dart';
import 'medals_screens.dart';
import 'map_downloader.dart';
import 'messages_screens.dart' show ChatPage, MessagesPage;
import 'suspended_page.dart';
import 'training_load_view.dart' show TrainingLoadPage;
import 'your_week.dart' show YourWeekPage;
import 'diagnostics.dart' show AppLog;
import 'weeks.dart';
import 'phone_link.dart';
import 'post_media.dart';
import 'social_screens.dart' show AlertsPage;
import 'profile_service.dart';
import 'social_service.dart';
import 'sync_service.dart';
import 'design/motion.dart';
import 'design/wp_navigation.dart';
import 'feed_screen.dart';
import 'log_screen.dart';
import 'maps_screen.dart';
import 'record_screen.dart';
import 'theme.dart';
import 'track_map.dart' show OfflineMap;
import 'you_screen.dart';
import 'design/wp_icons.dart';
import 'models.dart' show sportKeys;

/// The server this build talks to: `--dart-define=WAYPOINT_SERVER=https://...`. Without one the
/// account screens stay hidden and nothing uses the network.
const _server = String.fromEnvironment('WAYPOINT_SERVER');

/// The licences of what the app bundles beyond its Flutter packages, so they show in the app's
/// licence list with the rest: Waypoint itself (AGPL-3.0), the fonts and icons, the photo-check
/// models, BRouter and ZXing, and the Rust libraries in the core (docs/dependencies.md).
void _registerAssetLicences() {
  LicenseRegistry.addLicense(() async* {
    for (final (name, file) in const [
      ('Phosphor icons', 'PHOSPHOR-LICENSE.txt'),
      ('Material Symbols (sport icons)', 'MATERIAL-SYMBOLS-LICENSE.txt'),
      ('Google Sans Flex', 'OFL.txt'),
    ]) {
      yield LicenseEntryWithLineBreaks([
        name,
      ], await rootBundle.loadString('assets/fonts/$file'));
    }
    for (final (names, file) in const [
      (['Waypoint'], 'licenses/AGPL-3.0.txt'),
      (['Photo check models (NudeNet, CLIP)'], 'models/NOTICE.md'),
      (['BRouter (routing)'], 'licenses/BROUTER-LICENSE.txt'),
      (['ZXing (QR codes)', 'AndroidX', 'Media3'], 'licenses/APACHE-2.0.txt'),
      (['Rust libraries in the core'], 'licenses/RUST-CRATES.txt'),
      (['Rust libraries in the core (MIT)'], 'licenses/MIT.txt'),
      (['Rust libraries in the core (Apache-2.0)'], 'licenses/APACHE-2.0.txt'),
      (['Rust libraries in the core (BSD 3-Clause)'], 'licenses/BSD-3-CLAUSE.txt'),
      (['Rust libraries in the core (zlib)'], 'licenses/ZLIB.txt'),
      (['Rust libraries in the core (Unicode)'], 'licenses/UNICODE-3.0.txt'),
    ]) {
      yield LicenseEntryWithLineBreaks(names, await rootBundle.loadString('assets/$file'));
    }
  });
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  _registerAssetLicences();
  // Edge to edge: the app draws behind the status bar and the gesture bar, with no grey or
  // black strip; the clock, battery and gesture handle float over the page.
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  final backend = NativeBackend();
  final address = serverAddress(_server);
  final net = address == null ? null : HttpTransport(address);
  final ledger = net == null || address == null
      ? null
      : LedgerJoin(backend, net, address.authority);
  final account = net == null
      ? NoAccountService()
      : ServerAccountService(backend, net, ledger: ledger);
  final profile = net == null || address == null
      ? NoProfileService()
      : ServerProfileService(
          backend,
          net,
          account,
          address.authority,
          ledger: ledger,
          // Follows the server cannot see (plan-d4-follows.md); calls without sign-in go on
          // their own connection, closed after each request.
          follows: PrivateFollows(
            backend,
            net,
            HttpTransport(address, client: HttpClient(), closeEach: true),
          ),
        );
  final mediaNative = NativeMedia();
  final mediaHttp = address == null ? null : HttpMedia(address);
  final SocialService social = net == null || address == null
      ? NoSocialService()
      : ServerSocialService(
          backend,
          net,
          account,
          profile,
          address.authority,
          media: mediaHttp,
          mediaNative: mediaNative,
        );
  final deps = AppDeps(
    backend: backend,
    account: account,
    sync: net == null
        ? NoSyncService()
        : ServerSyncService(
            backend,
            net,
            account,
            ensureKeys: profile.ensureIdentity,
          ),
    profile: profile,
    mapFetch: address == null ? null : httpMapFetch(address),
    routingFetch: address == null ? null : httpRoutingFetch(address),
    serverBase: address,
    social: social,
    clubs: social is ServerSocialService
        ? ServerClubService(social)
        : NoClubService(),
    live: social is ServerSocialService
        ? ServerLiveShare(social)
        : NoLiveShare(),
    mediaNative: mediaNative,
    mediaHttp: mediaHttp,
    phone: NativePhoneLink(),
  );
  // Terrain and Satellite come from this phone first (offline), then the server.
  OfflineMap.tileStore = deps.mapStore;
  // One rule for when a week starts, everywhere (weeks.dart): the setting, else the phone's region.
  void weeks() => Weeks.firstDay =
      deps.settings.weekStart ??
      Weeks.ofRegion(PlatformDispatcher.instance.locale.countryCode);
  weeks();
  deps.settings.addListener(weeks);
  runApp(WaypointApp(deps: deps));
}

class WaypointApp extends StatelessWidget {
  const WaypointApp({super.key, required this.deps, this.applyOrientations});

  final AppDeps deps;

  /// Test hook; production uses the platform default.
  final Future<void> Function(List<DeviceOrientation>)? applyOrientations;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: deps.settings,
      builder: (context, _) => MaterialApp(
        title: 'Waypoint',
        themeMode: deps.settings.themeMode,
        theme: buildTheme(
          WaypointColors.of(deps.settings.accent, Brightness.light),
          Brightness.light,
        ),
        darkTheme: buildTheme(
          WaypointColors.of(deps.settings.accent, Brightness.dark),
          Brightness.dark,
        ),
        builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
          value: systemBars(Theme.of(context).brightness),
          child: child ?? const SizedBox.shrink(),
        ),
        home: OrientationPolicy(
          apply: applyOrientations,
          child: HomeShell(deps: deps),
        ),
      ),
    );
  }
}

/// The five tabs (UI-SPEC 4). Labels are words; icons only support them. Record sits in the
/// centre and is emphasised (PLAN.md 18.7).
final _tabs = <WpDestination>[
  for (final (label, icon) in [
    ('Feed', WpIcons.feed),
    ('Maps', WpIcons.map),
    ('Record', WpIcons.record),
    ('Log', WpIcons.log),
    ('You', WpIcons.you),
  ])
    WpDestination(
      label,
      icon,
      selectedIcon: WpIcons.filled(icon),
      emphasised: label == 'Record',
    ),
];

const _feedIndex = 0;
const _mapsIndex = 1;
const _youIndex = 4;
const _recordIndex = 2;
const _logIndex = 3;

class HomeShell extends StatefulWidget {
  const HomeShell({super.key, required this.deps});
  final AppDeps deps;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> with WidgetsBindingObserver {
  /// While the app is open on the Feed or You, follows are checked every two minutes, so a
  /// request or an approval shows up without leaving and coming back. Follow notes are sealed,
  /// so only the open app can read them (plan-d4-follows.md).
  Timer? _socialTimer;
  static const _socialEvery = Duration(minutes: 2);

  void _checkSocialSoon() {
    _socialTimer?.cancel();
    _socialTimer = Timer.periodic(_socialEvery, (_) {
      if (_index == _feedIndex || _index == _youIndex) widget.deps.refreshSocial();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Back in the app: check at once if a social tab is showing, then keep checking.
      if (_index == _feedIndex || _index == _youIndex) widget.deps.refreshSocial();
      _checkSocialSoon();
      _askHealthBackup();
      widget.deps.sync.resumed();
    } else if (state == AppLifecycleState.paused) {
      _socialTimer?.cancel();
      _socialTimer = null;
    }
  }

  // The tabs move between "with rail" and "without rail" layouts (recording hides the rail on
  // tablets). The key lets Flutter move them instead of rebuilding them, so no tab loses its
  // state (found on the tablet: the Saved message vanished after saving).
  final _tabsKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _checkSocialSoon();
    unawaited(
      widget.deps.init().then((_) {
        _settingsReady = true;
        _askHealthBackup();
      }),
    );
    // Signed in (now, or later from the account pages): ask about health data backup once.
    widget.deps.account.addListener(_askHealthBackup);
    widget.deps.maps.refresh();
    // Whether the server gives maps to anyone (then no sign-in is needed for them).
    unawaited(widget.deps.account.learnServer());
    // Maps for the places you go arrive by themselves on Wi-Fi.
    widget.deps.autoMaps.run();
    // Opened from a home-screen widget or a notification: go where it points.
    widget.deps.phone.onLaunch = _launch;
    widget.deps.openTab = _launch;
    widget.deps.phone.takeLaunch().then((t) {
      if (t != null && mounted) _launch(t);
    });
    // Waypoint's data was cleared: say so first, with a way to sign in (erase_phone.dart).
    widget.deps.phoneCleared.addListener(_cleared);
    _cleared();
    // A save that earned a medal: its moment, once.
    widget.deps.medals.fresh.addListener(_newMedals);
  }

  bool _settingsReady = false;
  bool _askingHealth = false;

  /// Health data is backed up only after the member says yes (health_consent.dart). Asked when
  /// signed in and not answered yet, only while this screen is on top, so it never covers the
  /// account pages (the recovery key comes first); tab changes and coming back try again.
  /// Suspended (four warnings): "Your account is paused" once per app run, with the appeals.
  /// It does not lock the member out of what is on the phone (suspended_page.dart).
  bool _suspendedShown = false;

  void _askHealthBackup() {
    final d = widget.deps;
    if (!_settingsReady || _askingHealth || !mounted) return;
    if (d.account.suspended && !_suspendedShown && !d.immersive.value) {
      if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
      _suspendedShown = true;
      _askingHealth = true;
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (mounted) {
          await Navigator.of(context).push<void>(
            MaterialPageRoute<void>(
              fullscreenDialog: true,
              builder: (_) => SuspendedPage(deps: d),
            ),
          );
        }
        _askingHealth = false;
      });
      return;
    }
    if (!d.account.suspended) _suspendedShown = false;
    if (!d.sync.available || d.account.session == null) return;
    if (d.settings.healthBackup != null) return;
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    _askingHealth = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) {
        _askingHealth = false;
        return;
      }
      final yes = await Navigator.of(context).push<bool>(
        MaterialPageRoute<bool>(
          fullscreenDialog: true,
          builder: (_) => const HealthConsentPage(),
        ),
      );
      _askingHealth = false;
      if (yes == null) return;
      d.settings.healthBackup = yes;
      unawaited(d.sync.syncNow());
    });
  }

  void _newMedals() {
    final fresh = widget.deps.medals.fresh.value;
    if (fresh.isEmpty || !mounted) return;
    widget.deps.medals.fresh.value = const [];
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) showNewMedals(context, fresh);
    });
  }

  void _cleared() {
    final d = widget.deps;
    if (!d.phoneCleared.value || !mounted) return;
    d.phoneCleared.removeListener(_cleared);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Navigator.of(context)
          .push(
            MaterialPageRoute<void>(
              fullscreenDialog: true,
              builder: (_) => ClearedWelcomePage(deps: d),
            ),
          )
          .whenComplete(d.clearedSeen);
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.deps.medals.fresh.removeListener(_newMedals);
    widget.deps.account.removeListener(_askHealthBackup);
    _socialTimer?.cancel();
    widget.deps.phoneCleared.removeListener(_cleared);
    widget.deps.phone.onLaunch = null;
    widget.deps.openTab = null;
    super.dispose();
  }

  void _launch(String target) {
    final d = widget.deps;
    // Close any page open on top (Notifications, a post), so the place asked for is what shows.
    // A page that refuses to close (a post being written, an edit, the recovery key) stays: a
    // tap never throws it away.
    final nav = Navigator.of(context);
    var held = false;
    nav.popUntil((r) {
      held = !r.isFirst && r.popDisposition == RoutePopDisposition.doNotPop;
      return r.isFirst || held;
    });
    // A tab asked for is now behind that page, so the page asks whether to close, as Back does.
    // A page asked for opens on top of it.
    if (held && _isTabTarget(target)) unawaited(nav.maybePop());
    if (target.startsWith('start:')) {
      // The Quick start widget: select the sport and begin recording at once.
      final sport = int.tryParse(target.substring(6));
      _select(_recordIndex);
      if (sport != null &&
          sport >= 0 &&
          sport < sportKeys.length &&
          !d.immersive.value) {
        d.settings.useSport(sport);
        d.startAsked.value = sport;
      }
      return;
    }
    if (target.startsWith('record:')) {
      final sport = int.tryParse(target.substring(7));
      // Not while recording: the running activity keeps its sport.
      if (sport != null &&
          sport >= 0 &&
          sport < sportKeys.length &&
          !d.immersive.value) {
        d.settings.useSport(sport);
      }
      _select(_recordIndex);
      return;
    }
    if (target.startsWith('chat:')) {
      // A message notification: that conversation, over the Messages list.
      if (_waitForSignIn(target)) return;
      _openChat(target.substring(5));
      return;
    }
    switch (target) {
      case 'finish':
        // Finish in the recording notification: finish here, then the Save screen.
        _select(_recordIndex);
        d.finishAsked.value++;
      case 'log' || 'last':
        d.logView.value = 0;
        _select(_logIndex);
      case 'progress':
        d.logView.value = 1;
        _select(_logIndex);
      case 'week':
        // The This week widget: Progress, with Your week on top.
        d.logView.value = 1;
        _select(_logIndex);
        Navigator.of(
          context,
        ).push(MaterialPageRoute<void>(builder: (_) => YourWeekPage(deps: d)));
      case 'load':
        // The Training load widget: Progress, with the Training load page on top.
        d.logView.value = 1;
        _select(_logIndex);
        unawaited(_openLoad());
      case 'health':
        // Health Connect asked what Waypoint does with the data (its permissions rationale, or
        // Android's permission usage): the privacy policy, at its Health Connect section.
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => const PrivacyPolicyPage(section: 'Health Connect'),
          ),
        );
      case 'alerts' || 'messages':
        if (_waitForSignIn(target)) return;
        _select(_feedIndex);
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => target == 'alerts'
                ? AlertsPage(deps: d)
                : MessagesPage(deps: d),
          ),
        );
    }
  }

  /// Whether [target] shows a tab itself, with no page of its own on top.
  static bool _isTabTarget(String target) =>
      target.startsWith('start:') ||
      target.startsWith('record:') ||
      const {'finish', 'log', 'last', 'progress'}.contains(target);

  /// Opened from a notification before the saved sign-in was read: waits for it, then opens
  /// [target]. Signed out: stays put. True when not signed in (yet).
  bool _waitForSignIn(String target) {
    final d = widget.deps;
    if (d.account.session != null) return false;
    if (!d.accountRestoredDone) {
      d.accountRestored.then((_) {
        if (mounted && d.account.session != null) _launch(target);
      });
    }
    return true;
  }

  Future<void> _openLoad() async {
    final d = widget.deps;
    final nav = Navigator.of(context);
    try {
      final items = await d.logItems();
      if (!mounted) return;
      unawaited(
        nav.push(
          MaterialPageRoute<void>(
            builder: (_) =>
                TrainingLoadPage(deps: d, items: items, now: DateTime.now()),
          ),
        ),
      );
    } on Exception catch (e) {
      AppLog.add('open training load', e);
    }
  }

  /// Messages, then the conversation [id] on top (Back goes to the list). A conversation that is
  /// gone (deleted, or left) leaves the list showing.
  Future<void> _openChat(String id) async {
    final d = widget.deps;
    _select(_feedIndex);
    final nav = Navigator.of(context);
    unawaited(
      nav.push(MaterialPageRoute<void>(builder: (_) => MessagesPage(deps: d))),
    );
    try {
      final chat = (await d.social.chats())
          .where((c) => c.id == id)
          .firstOrNull;
      if (chat == null || !mounted) return;
      unawaited(
        nav.push(
          MaterialPageRoute<void>(
            builder: (_) => ChatPage(deps: d, chat: chat),
          ),
        ),
      );
    } on Exception catch (e) {
      AppLog.add('open a chat from a notification', e);
    }
  }

  // Opens on Record: the Feed is still empty until accounts exist.
  int _index = _recordIndex;

  /// Tabs built so far. Record (which must notice a recording started elsewhere) and the Feed
  /// (which keeps profile, keys and posts fresh) start at once; Maps, Log and You are built the
  /// first time they open, so starting the app does not load a map nobody is looking at.
  final _built = <int>{_recordIndex, _feedIndex};

  void _select(int i) {
    // Reload the Log every time its tab opens, so it can never show a stale list. Only that tab
    // reloads: the other screens, the backup and the widgets follow real changes (logRevision).
    if (i == _logIndex) widget.deps.logOpened.value++;
    // The Feed reloads its posts (and so refreshes your profile and keys); You refreshes them too.
    if (i == _feedIndex) widget.deps.feedOpened.value++;
    if (i == _youIndex) widget.deps.refreshSocial();
    // Opening Maps fetches any map the places you go still need.
    if (i == _mapsIndex) widget.deps.autoMaps.run();
    setState(() {
      _index = i;
      _built.add(i);
    });
    _askHealthBackup();
  }

  Widget _body(int i) => switch (i) {
    0 => FeedScreen(deps: widget.deps, onRecord: () => _select(_recordIndex)),
    1 => MapsScreen(deps: widget.deps),
    2 => RecordScreen(deps: widget.deps),
    3 => LogScreen(deps: widget.deps),
    _ => ContentColumn(child: YouScreen(deps: widget.deps)),
  };

  @override
  Widget build(BuildContext context) {
    final rail = useRail(MediaQuery.sizeOf(context));

    // IndexedStack keeps the Record screen (and its timer) alive while other tabs are open.
    // Hidden tabs keep their place but not their animations (TickerMode).
    final stack = IndexedStack(
      index: _index,
      children: [
        for (var i = 0; i < _tabs.length; i++)
          _built.contains(i) || i == _index
              ? TickerMode(enabled: i == _index, child: _body(i))
              : const SizedBox.shrink(),
      ],
    );

    return ValueListenableBuilder<bool>(
      valueListenable: widget.deps.immersive,
      builder: (context, immersive, _) {
        // Recording and finishing take the whole screen, with no tab bar or rail.
        final hideNav = immersive && _index == _recordIndex;
        final (tuckCurve, tuck) = WpMotion.curve(context, WpMotion.morph);
        // No shared top bar: each tab draws its own large title (or, on Record and Maps, floats
        // its controls over the map), as in the wireframes.
        final body = Scaffold(
          key: _tabsKey,
          // The bar floats: each tab's content runs on behind it, and its lists leave room at
          // the end (wpListPadding) so the last row scrolls clear of it.
          extendBody: true,
          body: stack,
          // Starting a recording tucks the tab bar away downwards while the Record dock glides
          // onto the bottom edge; it slides back up when the recording ends (ADR 0024).
          bottomNavigationBar: rail
              ? null
              : AnimatedSwitcher(
                  duration: tuck,
                  switchInCurve: tuckCurve,
                  switchOutCurve: tuckCurve,
                  transitionBuilder: (child, a) => SlideTransition(
                    position: Tween(
                      begin: const Offset(0, 1.5),
                      end: Offset.zero,
                    ).animate(a),
                    child: child,
                  ),
                  child: hideNav
                      ? const SizedBox.shrink(key: ValueKey('tucked'))
                      : WpNavigationBar(
                          key: const ValueKey('tabs'),
                          destinations: _tabs,
                          selected: _index,
                          onSelected: _select,
                        ),
                ),
        );
        if (!rail || hideNav) return body;

        // Medium and expanded windows: a side rail with text labels always shown.
        // The rail's surface runs the full height, under the status bar and the taskbar; only
        // its buttons and the page keep clear of them.
        return Scaffold(
          body: Row(
            children: [
              ColoredBox(
                color: context.wp.surface,
                child: SafeArea(
                  right: false,
                  child: WpNavigationRail(
                    destinations: _tabs,
                    selected: _index,
                    onSelected: _select,
                  ),
                ),
              ),
              Expanded(
                child: SafeArea(
                  top: false,
                  left: false,
                  right: false,
                  child: body,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
