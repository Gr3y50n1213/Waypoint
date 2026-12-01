// The accessibility pass (2026-11-17, docs/accessibility-2026-11-17.md): every main screen is
// opened with the test fakes and checked the way a screen reader and a large-text setting see
// it. Flutter's own guidelines check touch size (48 dp on Android), that every tappable thing
// has a name, and text contrast; our own checks add that every button can really be pressed
// by a screen reader, and that nothing overflows at 200% text.
//
// A check that fails only because of how something looks today is not changed here (the owner
// approves every visible change first). Each such case is listed in [awaitingApproval] with
// the proposal it belongs to; a new failure anywhere else fails the test.

import 'dart:ui' show Tristate;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vector_map_tiles_pmtiles/vector_map_tiles_pmtiles.dart';
import 'package:waypoint_app/account_service.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/design/wp_palette.dart';
import 'package:waypoint_app/main.dart';
import 'package:waypoint_app/profile_service.dart';
import 'package:waypoint_app/record_screen.dart';
import 'package:waypoint_app/share_card.dart';
import 'package:waypoint_app/theme.dart';
import 'package:waypoint_app/track_map.dart';

import 'parity/parity.dart' show loadParityFonts;
import 'parity/seed.dart';
import 'support/fake_account.dart';
import 'support/fake_backend.dart';
import 'support/fake_profile.dart';
import 'support/fake_social.dart';

const phone = Size(412, 915);

/// Touch targets allowed under 48 dp, keyed by the start of the spoken name (a closing quote
/// makes the name exact). Empty since proposal 1 of the doc was adopted on 2026-11-17.
const awaitingApproval = <String, String>{};

/// The screens checked: the steps to reach each from a fresh start, by the words, spoken name
/// or tooltip of what is tapped.
const screens = <List<String>>[
  ['Feed'],
  ['Feed', 'Afternoon run'],
  ['Feed', 'This week'],
  ['Feed', 'New post'],
  ['Feed', 'Search people'],
  ['Feed', 'Notifications'],
  ['Feed', 'Messages'],
  ['Feed', 'Clubs'],
  ['Feed', 'Challenges'],
  ['Maps'],
  ['Record'],
  ['Record', 'Add manually'],
  ['Record', 'Options'],
  ['Log'],
  ['Log', 'Activities'],
  ['Log', 'Progress'],
  ['Log', 'Records'],
  ['Log', 'Add an activity'],
  ['Log', 'Search'],
  ['You'],
  ['You', 'Edit profile'],
  ['You', 'Add a goal'],
  ['You', 'Settings'],
  ['You', 'Settings', 'Units'],
  ['You', 'Settings', 'Appearance'],
  ['You', 'Settings', 'Your body'],
  ['You', 'Settings', 'Voice cues'],
  ['You', 'Settings', 'Privacy center'],
  ['You', 'Settings', 'Sensors and apps'],
  ['You', 'Settings', 'Backup'],
  ['You', 'Settings', 'Offline maps'],
  ['You', 'Settings', 'About Waypoint'],
  ['You', 'Settings', 'Sign out'],
];

Future<AppDeps> seeded({bool dark = false}) async {
  final deps = await seededDeps(
    account: FakeAccount(
      session: const AccountSession(
        token: 'tok',
        accountId: 'acc1',
        username: 'sam',
      ),
    ),
    profile: FakeProfile(
      mine: const MyProfile(
        username: 'sam@waypoint.example.org',
        displayName: 'Sam Carter',
        bio: 'Early runs, slow rides.',
        isPublic: false,
        findable: false,
        followers: 42,
        following: 38,
        requests: 0,
        hasAvatar: false,
        hasCover: false,
        photoRev: 0,
      ),
    ),
    social: FakeSocial()..posts = [friendPost()],
  );
  if (dark) (deps.backend as FakeBackend).prefs['theme'] = 'dark';
  return deps;
}

void phoneView(WidgetTester t, {double scale = 1}) {
  t.view.physicalSize = phone;
  t.view.devicePixelRatio = 1.0;
  t.view.padding = const FakeViewPadding(top: 24, bottom: 16);
  t.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(() {
    t.view.reset();
    t.platformDispatcher.clearTextScaleFactorTestValue();
  });
}

/// The tallest vertical list on screen, for reaching rows further down.
Finder? mainList() {
  final all = find.byType(Scrollable).evaluate().where((e) {
    final s = e.widget as Scrollable;
    return axisDirectionToAxis(s.axisDirection) == Axis.vertical;
  }).toList();
  if (all.isEmpty) return null;
  all.sort((a, b) => b.size!.height.compareTo(a.size!.height));
  return find.byElementPredicate((e) => e == all.first);
}

/// Taps what is named [name] (its words, spoken name or tooltip), scrolling the main list down
/// to it when it is further down. False when it is not there.
Future<bool> go(WidgetTester t, String name) async {
  Finder named() {
    for (final f in [
      find.text(name),
      find.bySemanticsLabel(name),
      find.byTooltip(name),
    ]) {
      if (f.evaluate().isNotEmpty) return f;
    }
    return find.text(name);
  }

  var f = named();
  final list = mainList();
  if (f.evaluate().isEmpty && list != null) {
    // Settings at 200% text is long: keep going until the row is built.
    for (var i = 0; i < 30 && f.evaluate().isEmpty; i++) {
      await t.drag(list, const Offset(0, -300), warnIfMissed: false);
      await t.pumpAndSettle();
      f = named();
    }
  }
  if (f.evaluate().isEmpty) return false;
  await t.ensureVisible(f.last);
  await t.pumpAndSettle();
  await t.tap(f.last, warnIfMissed: false);
  await t.pumpAndSettle();
  return true;
}

bool _waiting(String line) =>
    awaitingApproval.keys.any((k) => line.contains('label: "$k'));

/// Everything wrong on the screen as it is now, one line each.
Future<List<String>> problems(
  WidgetTester t,
  String where, {
  bool contrast = true,
  bool scrolled = false,
}) async {
  final found = <String>[];
  for (final (name, g) in [
    ('touch size', androidTapTargetGuideline),
    ('name', labeledTapTargetGuideline),
    if (contrast) ('contrast', textContrastGuideline),
  ]) {
    final e = await g.evaluate(t);
    if (e.passed) continue;
    final entries = e.reason!
        .split(RegExp(r'(?=SemanticsNode#)'))
        .map(
          (s) => s
              .replaceAll(RegExp(r'See also: \S+'), '')
              .replaceAll(RegExp(r'\s+'), ' ')
              .trim(),
        )
        .where((s) => s.startsWith('SemanticsNode'))
        .where((s) => !_waiting(s))
        // After a scroll, a button cut off by the top edge of the list only looks short.
        .where(
          (s) =>
              !scrolled ||
              name != 'touch size' ||
              !RegExp(r'Rect\.fromLTRB\([\d.]+, 0\.0,').hasMatch(s),
        );
    for (final s in entries) {
      found.add('$where, $name: $s');
    }
  }
  // A button a screen reader cannot press: a role without the action (the old
  // "excludeSemantics over a tap" mistake). Disabled and already chosen ones are fine.
  final root =
      t.binding.renderViews.first.owner!.semanticsOwner!.rootSemanticsNode!;
  void visit(SemanticsNode n) {
    final d = n.getSemanticsData();
    final pressable =
        d.hasAction(SemanticsAction.tap) ||
        d.hasAction(SemanticsAction.longPress);
    final off = d.flagsCollection.isEnabled == Tristate.isFalse;
    if (d.flagsCollection.isButton &&
        !pressable &&
        !off &&
        d.flagsCollection.isSelected != Tristate.isTrue &&
        !n.isMergedIntoParent) {
      found.add('$where: button "${d.label}" has no tap for a screen reader');
    }
    n.visitChildren((c) {
      visit(c);
      return true;
    });
  }

  visit(root);
  return found;
}

/// Opens the app and follows [steps]; fails if a step is not there.
Future<void> open(
  WidgetTester t,
  List<String> steps, {
  bool dark = false,
}) async {
  await t.pumpWidget(WaypointApp(deps: await seeded(dark: dark)));
  await t.pumpAndSettle();
  for (final s in steps) {
    expect(await go(t, s), isTrue, reason: 'could not reach "$s" in $steps');
  }
}

void main() {
  // The screen-reader checks run with the test font, whose solid letters let Flutter's contrast
  // check read the text colour; with real, thin letters it reads the soft edges and reports
  // grey text that is fine (by calculation) as failing. The 200% group, last in this file,
  // loads the real fonts, because the test font is wider than real text and would overflow
  // where the app does not.
  setUp(() => OfflineMap.loader = (_) => Future.error('no map file in tests'));
  tearDown(() => OfflineMap.loader = PmTilesVectorTileProvider.fromSource);

  group('screen reader and touch size', () {
    for (final steps in screens) {
      final where = steps.join(' > ');
      testWidgets(where, (t) async {
        final semantics = t.ensureSemantics();
        phoneView(t);
        await open(t, steps);
        final found = await problems(t, where);
        // Further down the same screen: names, sizes and buttons (contrast once is enough).
        final list = mainList();
        for (var i = 1; list != null && i <= 3; i++) {
          await t.drag(list, const Offset(0, -500), warnIfMissed: false);
          await t.pumpAndSettle();
          found.addAll(
            await problems(
              t,
              '$where (scrolled)',
              contrast: false,
              scrolled: true,
            ),
          );
        }
        expect(found.toSet().toList(), isEmpty);
        semantics.dispose();
      });
    }

    for (final tab in ['Feed', 'Maps', 'Record', 'Log', 'You']) {
      testWidgets('$tab in the dark', (t) async {
        final semantics = t.ensureSemantics();
        phoneView(t);
        await open(t, [tab], dark: true);
        expect(await problems(t, '$tab dark'), isEmpty);
        semantics.dispose();
      });
    }
  });

  group('a screen reader can do what a finger can', () {
    testWidgets('each tab in the bottom bar opens from the screen reader', (
      t,
    ) async {
      final semantics = t.ensureSemantics();
      phoneView(t);
      await open(t, const []);
      final owner = t.binding.renderViews.first.owner!.semanticsOwner!;
      for (final tab in ['Maps', 'Log', 'You', 'Record', 'Feed']) {
        final node = t.getSemantics(find.bySemanticsLabel(tab).last);
        expect(
          node.getSemanticsData().hasAction(SemanticsAction.tap),
          isTrue,
          reason: tab,
        );
        owner.performAction(node.id, SemanticsAction.tap);
        await t.pumpAndSettle();
        final now = t.getSemantics(find.bySemanticsLabel(tab).last);
        expect(
          now.getSemanticsData().flagsCollection.isSelected == Tristate.isTrue,
          isTrue,
          reason: '$tab is open after the screen reader pressed it',
        );
      }
      semantics.dispose();
    });

    testWidgets('Share under a post is its own button, apart from the post', (
      t,
    ) async {
      final semantics = t.ensureSemantics();
      phoneView(t);
      await open(t, const ['Feed']);
      final owner = t.binding.renderViews.first.owner!.semanticsOwner!;
      final share = t.getSemantics(find.bySemanticsLabel('Share').first);
      final d = share.getSemanticsData();
      expect(d.hasAction(SemanticsAction.tap), isTrue);
      expect(d.label, 'Share', reason: 'not read together with the whole post');
      owner.performAction(share.id, SemanticsAction.tap);
      await t.pumpAndSettle();
      expect(find.byType(ShareCardPage), findsOneWidget);
      semantics.dispose();
    });

    testWidgets(
      'while recording: Pause is pressed, Finish is held, both 64 dp or more',
      (t) async {
        final semantics = t.ensureSemantics();
        phoneView(t);
        final b = FakeBackend();
        await t.pumpWidget(
          MaterialApp(
            theme: buildTheme(WaypointColors.light, Brightness.light),
            home: Scaffold(
              body: RecordScreen(
                deps: AppDeps(backend: b),
                pollEvery: const Duration(milliseconds: 100),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        final owner = t.binding.renderViews.first.owner!.semanticsOwner!;
        final start = t.getSemantics(
          find.bySemanticsLabel(RegExp(r'^(Start|Allow location and start) ')),
        );
        owner.performAction(start.id, SemanticsAction.tap);
        await t.pumpAndSettle(const Duration(seconds: 1));
        expect(b.calls, contains('start:0'));

        // Said aloud when it changes.
        final state = t.getSemantics(find.bySemanticsLabel('Recording').first);
        expect(state.getSemanticsData().flagsCollection.isLiveRegion, isTrue);

        // The controls used during an activity are 64 dp or more (UI spec 2.4), and each
        // one a screen reader can press.
        void big(List<String> names) {
          for (final name in names) {
            final f = find.bySemanticsLabel(name);
            if (f.evaluate().isEmpty) continue;
            final n = t.getSemantics(f.first);
            final d = n.getSemanticsData();
            expect(
              d.hasAction(SemanticsAction.tap) ||
                  d.hasAction(SemanticsAction.longPress),
              isTrue,
              reason: name,
            );
            expect(n.rect.width, greaterThanOrEqualTo(64), reason: name);
            expect(n.rect.height, greaterThanOrEqualTo(64), reason: name);
          }
        }

        expect(find.bySemanticsLabel('Pause'), findsOneWidget);
        big(['Pause', 'Lap', 'Map', 'Finish, hold to finish']);

        final pause = t.getSemantics(find.bySemanticsLabel('Pause'));
        owner.performAction(pause.id, SemanticsAction.tap);
        await t.pumpAndSettle(const Duration(seconds: 1));
        expect(find.bySemanticsLabel('Paused'), findsOneWidget);
        big(['Resume', 'Lap', 'Finish, hold to finish']);

        // Finish is a hold, so a screen reader offers "double tap and hold".
        final finish = t.getSemantics(
          find.bySemanticsLabel('Finish, hold to finish'),
        );
        expect(
          finish.getSemanticsData().hasAction(SemanticsAction.longPress),
          isTrue,
        );
        semantics.dispose();
      },
    );
  });

  group('200% text', () {
    setUpAll(loadParityFonts);
    for (final steps in screens) {
      final where = steps.join(' > ');
      testWidgets(where, (t) async {
        phoneView(t, scale: 2);
        final errors = <String>[];
        final old = FlutterError.onError;
        FlutterError.onError = (d) {
          final first = d.exceptionAsString().split('\n').first;
          final at =
              RegExp(r'lib/[\w/]+\.dart:\d+')
                  .firstMatch(d.toString())
                  ?.group(0) ??
              '';
          final line = '$where: $first $at';
          if (!errors.contains(line)) errors.add(line);
        };
        try {
          await open(t, steps);
          final list = mainList();
          for (var i = 1; list != null && i <= 3; i++) {
            await t.drag(list, const Offset(0, -500), warnIfMissed: false);
            await t.pumpAndSettle();
          }
        } finally {
          FlutterError.onError = old;
        }
        expect(errors, isEmpty);
      });
    }
  });

  group('colour contrast of token pairs beyond the approved list', () {
    // palette_test.dart checks the pairs the palette itself promises. These are the other pairs
    // the screens use. The ones under the line today are proposals in the doc, not changed here;
    // the test fails if any other pair drops under the line.
    // Empty: proposals 2, 3 and 4 of the doc were adopted on 2026-11-17.
    const knownShort = <String>{};

    test('every accent, light and dark', () {
      Color tint(Color c, Color on) =>
          Color.alphaBlend(c.withValues(alpha: 0.14), on);
      // A pill's tint (components.dart, proposal 3).
      Color pillTint(Color c, Color on) =>
          Color.alphaBlend(c.withValues(alpha: 0.12), on);
      final short = <String>{};
      final report = <String>[];
      for (final a in WpAccent.all) {
        for (final b in Brightness.values) {
          final p = WpPalette.of(a, b);
          final w = WaypointColors.of(a, b);
          final pairs = <(String, Color, Color, double)>[
            // Text, 4.5 to 1 (WCAG 1.4.3).
            (
              'grey words in a selected row: muted / selected',
              p.muted,
              p.selected,
              4.5,
            ),
            (
              'Record week card: onPrimaryContainer at 78% / primaryContainer',
              Color.alphaBlend(
                p.onPrimaryContainer.withValues(alpha: 0.78),
                p.primaryContainer,
              ),
              p.primaryContainer,
              4.5,
            ),
            ('danger / surface2', p.danger, p.surface2, 4.5),
            ('danger / surface3', p.danger, p.surface3, 4.5),
            ('warning / background', p.warning, p.background, 4.5),
            ('warning / surface2', p.warning, p.surface2, 4.5),
            ('positive / background', p.positive, p.background, 4.5),
            ('positive / surface2', p.positive, p.surface2, 4.5),
            (
              'destructive button: background / danger',
              p.background,
              p.danger,
              4.5,
            ),
            ('snack bar: background / ink', p.background, p.ink, 4.5),
            (
              'pill: muted on its tint',
              p.muted,
              pillTint(p.muted, p.surface1),
              4.5,
            ),
            (
              'pill: positive on its tint',
              p.positive,
              pillTint(p.positive, p.surface1),
              4.5,
            ),
            (
              'pill: warning on its tint',
              p.warning,
              pillTint(p.warning, p.surface1),
              4.5,
            ),
            (
              'pill: danger on its tint',
              p.danger,
              pillTint(p.danger, p.surface1),
              4.5,
            ),
            (
              'pill: primary on its tint',
              p.primary,
              pillTint(p.primary, p.surface1),
              4.5,
            ),
            // Lines, icons and control edges, 3 to 1 (WCAG 1.4.11).
            ('outline / surface2', p.outline, p.surface2, 3),
            ('switch thumb: outline / surface3', p.outline, p.surface3, 3),
            ('chart line: trail / surface1', p.trail, p.surface1, 3),
            ('chart line: trail / background', p.trail, p.background, 3),
            (
              'third chart series: tertiary / surface1',
              w.tertiary,
              p.surface1,
              3,
            ),
            ('streak flame / surface1', p.flame, p.surface1, 3),
            (
              'metric icon: primary on its tint',
              p.primary,
              tint(p.primary, p.surface1),
              3,
            ),
            (
              'slider track: outline / background',
              p.outline,
              p.background,
              3,
            ),
            (
              'slider track on a card: outline / surface1',
              p.outline,
              p.surface1,
              3,
            ),
          ];
          for (final (name, fg, bg, need) in pairs) {
            final r = contrastRatio(fg, bg);
            if (r < need - 0.001) {
              short.add('$name (${b.name})');
              report.add(
                '$name, ${a.name} ${b.name}: ${r.toStringAsFixed(2)} to 1, needs $need',
              );
            }
          }
        }
      }
      for (final l in report) {
        debugPrint('CONTRAST $l');
      }
      expect(short.difference(knownShort), isEmpty);
    });
  });
}
