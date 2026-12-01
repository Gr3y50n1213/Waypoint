import 'dart:async';

import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:material_ui/material_ui.dart';

import 'community_rules.dart';

import 'account_screens.dart';
import 'appearance_page.dart';
import 'body_sheet.dart';
import 'deps.dart';
import 'design/components.dart';
import 'models.dart' show PermissionState;
import 'design/gallery.dart';
import 'design/wp_icons.dart';
import 'design/wp_layout.dart';
import 'design/wp_overlays.dart';
import 'erase_phone.dart';
import 'export_all.dart';
import 'format.dart';
import 'streak_sheet.dart';
import 'theme.dart';
import 'voice_cues.dart';
import 'weeks.dart';
import 'you_pages.dart';

/// Settings, behind the gear on You (docs/plan-polish-pass.md 1.5): every setting in one place,
/// grouped as people look for them. Deleting the data on this phone is last, red and on its own.
class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, required this.deps});
  final AppDeps deps;

  /// "All on", "Off" or how many kinds are on.
  String _notifyValue() {
    final s = deps.settings;
    final on = [
      for (final (k, _) in Settings.notifyKinds)
        if (s.notifyOn(k)) k,
    ].length;
    final all = Settings.notifyKinds.length;
    return on == all
        ? 'All on'
        : on == 0
        ? 'Off'
        : '$on of $all on';
  }

  void _open(BuildContext context, Widget page) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

  Future<void> _signOut(BuildContext context) async {
    final ok = await showWpConfirm(
      context,
      title: 'Sign out?',
      message: 'Your activities stay on this phone. Nothing is deleted.',
      confirm: 'Sign out',
    );
    if (ok) await deps.account.signOut();
  }

  Future<void> _units(BuildContext context) async {
    final v = await showWpChoiceSheet<bool>(
      context,
      title: 'Units',
      options: const [(false, 'Metric (km, m)'), (true, 'Imperial (mi, ft)')],
      selected: deps.settings.imperial,
    );
    if (v != null) deps.settings.imperial = v;
  }

  Future<void> _weekStart(BuildContext context) async {
    final s = deps.settings;
    final phone = Weeks.ofRegion(
      PlatformDispatcher.instance.locale.countryCode,
    );
    final v = await showWpChoiceSheet<int>(
      context,
      title: 'Week starts on',
      options: [
        (0, 'As the phone does'),
        for (final d in [DateTime.sunday, DateTime.monday, DateTime.saturday])
          (d, Weeks.nameOf(d)),
      ],
      details: {0: Weeks.nameOf(phone)},
      selected: s.weekStart ?? 0,
    );
    if (v != null) s.weekStart = v == 0 ? null : v;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        deps.settings,
        deps.account,
        deps.maps,
        deps.settingsNotice,
      ]),
      builder: (context, _) {
        final s = deps.settings;
        final signedIn = deps.account.session != null;
        final maps = deps.maps.regions.length;
        final theme = switch (s.themeMode) {
          ThemeMode.light => 'Light',
          ThemeMode.dark => 'Dark',
          _ => 'System',
        };
        return WpPage(
          title: 'Settings',
          children: [
            if (deps.settingsNotice.value != null)
              NoticeBanner(deps.settingsNotice.value!),
            if (deps.account.available) ...[
              const WpGroupLabel('Account'),
              WpGroup([
                WpGroupRow(
                  'Account',
                  icon: WpIcons.person,
                  value: deps.account.session?.username ?? 'Not signed in',
                  subtitle: signedIn
                      ? null
                      : 'Back up your activities and use a second device.',
                  onTap: () => _open(
                    context,
                    signedIn ? AccountPage(deps: deps) : SignInPage(deps: deps),
                  ),
                ),
                if (signedIn)
                  // What Android allows comes first: "All on" while Android blocks them is wrong.
                  FutureBuilder<PermissionState>(
                    future: deps.backend.permissions(),
                    builder: (context, snap) => WpGroupRow(
                      'Notifications',
                      icon: WpIcons.bell,
                      value: snap.data?.notifications == false
                          ? 'Blocked by Android'
                          : _notifyValue(),
                      onTap: () =>
                          _open(context, NotificationsPage(deps: deps)),
                    ),
                  ),
              ]),
            ],
            const WpGroupLabel('Preferences'),
            WpGroup([
              WpGroupRow(
                'Units',
                icon: WpIcons.distance,
                value: s.imperial ? 'Imperial' : 'Metric',
                onTap: () => _units(context),
              ),
              WpGroupRow(
                'Appearance',
                icon: WpIcons.palette,
                value: '$theme, ${s.accent.name}',
                onTap: () => _open(context, AppearancePage(deps: deps)),
              ),
              WpGroupRow(
                'Week starts on',
                icon: WpIcons.calendar,
                subtitle: 'For the streak, the Log and Progress',
                value: s.weekStart == null
                    ? 'Phone (${Weeks.nameOf(Weeks.firstDay)})'
                    : Weeks.nameOf(s.weekStart!),
                onTap: () => _weekStart(context),
              ),
              WpGroupRow(
                'Streak goal',
                icon: WpIcons.streak,
                subtitle: 'Activities in a week that keep your streak going',
                value: '${s.streakTarget} a week',
                onTap: () => chooseWeeklyTarget(context, s),
              ),
              WpGroupRow(
                'Your body',
                icon: WpIcons.heartRate,
                subtitle: 'For calories and training load',
                value: bodySummary(s.body, s.imperial),
                onTap: () => showBodySheet(context, s),
              ),
            ]),
            const WpGroupLabel('Recording'),
            WpGroup([
              WpGroupRow(
                'Voice cues',
                icon: WpIcons.soundOn,
                subtitle: 'What is said while you record, and the voice',
                value: s.voice.when(s.imperial),
                onTap: () => _open(context, VoiceCuesPage(deps: deps)),
              ),
              WpGroupSwitch(
                'Glove mode',
                icon: WpIcons.workout,
                subtitle: 'Bigger buttons and numbers on Record',
                value: s.gloveMode,
                onChanged: (v) => s.gloveMode = v,
              ),
              WpGroupSwitch(
                'Haptics',
                icon: WpIcons.cheer,
                subtitle: 'Small taps you feel when you cheer, switch or save',
                value: s.haptics,
                onChanged: (v) => s.haptics = v,
              ),
            ]),
            const WpGroupLabel('Privacy'),
            WpGroup([
              WpGroupRow(
                'Privacy center',
                icon: WpIcons.lockSimple,
                subtitle: 'Who sees what, privacy zones, what the server keeps',
                onTap: () => _open(context, PrivacyCenterPage(deps: deps)),
              ),
              WpGroupRow(
                'Posts marked sensitive',
                icon: WpIcons.eye,
                value: s.hideSensitive ? 'Never show' : 'Blur them',
                subtitle: 'Members reported them. Blur them until you tap, or leave them out of your Feed.',
                onTap: () async {
                  final v = await showWpChoiceSheet<bool>(
                    context,
                    title: 'Posts marked sensitive',
                    options: const [(false, 'Blur them'), (true, 'Never show')],
                    selected: s.hideSensitive,
                  );
                  if (v != null) s.hideSensitive = v;
                },
              ),
              WpGroupRow(
                'Heart rate in public activities',
                icon: WpIcons.heartRate,
                value: s.heartRatePublic == true ? 'Show it' : 'Hide it',
                subtitle: 'Anyone can see a public activity. Followers-only activities are locked and always keep it.',
                onTap: () async {
                  final v = await showWpChoiceSheet<bool>(
                    context,
                    title: 'Heart rate in public activities',
                    options: const [(false, 'Hide it'), (true, 'Show it')],
                    selected: s.heartRatePublic == true,
                  );
                  if (v != null) s.heartRatePublic = v;
                },
              ),
              WpGroupRow(
                'Community rules',
                icon: WpIcons.club,
                onTap: () => _open(context, const CommunityRulesPage()),
              ),
            ]),
            const WpGroupLabel('Connections'),
            WpGroup([
              WpGroupRow(
                'Sensors and apps',
                subtitle: 'Heart rate, Health Connect, Strava, files',
                icon: WpIcons.devices,
                onTap: () => _open(context, SensorsAndAppsPage(deps: deps)),
              ),
            ]),
            const WpGroupLabel('Your data'),
            WpGroup([
              WpGroupRow(
                'Backup',
                icon: WpIcons.cloudUp,
                subtitle: signedIn ? null : 'Only on this phone for now',
                onTap: () => _open(context, BackupHealthPage(deps: deps)),
              ),
              if (signedIn)
                WpGroupRow(
                  'Back up health data',
                  icon: WpIcons.heartRate,
                  value: switch (s.healthBackup) {
                    true => 'Yes',
                    false => 'No',
                    null => 'Not asked yet',
                  },
                  subtitle: 'Activities, routes, routines and heart rate, locked before they leave this phone',
                  onTap: () async {
                    final v = await showWpChoiceSheet<bool>(
                      context,
                      title: 'Back up health data',
                      options: const [(true, 'Yes, back them up'), (false, 'Keep them on this phone only')],
                      details: const {
                        true: 'A locked copy goes to your server, so you can get them back on a new phone.',
                        false: 'The locked copies are deleted from the server. Your phones keep theirs.',
                      },
                      selected: s.healthBackup ?? false,
                    );
                    if (v == null) return;
                    s.healthBackup = v;
                    unawaited(deps.sync.syncNow());
                  },
                ),
              WpGroupRow(
                'Export all activities',
                icon: WpIcons.file,
                subtitle: 'One file with everything, to keep or to move to another app',
                onTap: () => exportAllActivities(context, deps),
              ),
              if (signedIn)
                WpGroupRow(
                  'Download what the server holds',
                  icon: WpIcons.file,
                  subtitle: 'Your account, devices, follows, posts, reports you made, warnings and appeals, in one file. Locked items stay locked.',
                  onTap: () => downloadServerData(context, deps),
                ),
              WpGroupRow(
                'Offline maps',
                icon: WpIcons.map,
                value: maps == 1 ? '1 area' : '$maps areas',
                onTap: () => _open(context, OfflineMapsPage(deps: deps)),
              ),
            ]),
            const WpGroupLabel('Help'),
            WpGroup([
              WpGroupRow(
                'About Waypoint',
                icon: WpIcons.info,
                subtitle: 'Version, licences, privacy policy',
                onTap: () => _open(context, const AboutPage()),
              ),
              WpGroupRow(
                'Diagnostics',
                icon: WpIcons.gear,
                subtitle: 'What went wrong, with no personal data',
                onTap: () => _open(context, const DiagnosticsPage()),
              ),
              if (kDebugMode)
                WpGroupRow(
                  'Design gallery',
                  icon: WpIcons.palette,
                  value: 'Debug builds',
                  onTap: () => _open(context, const DesignGalleryPage()),
                ),
            ]),
            if (signedIn) ...[
              const SizedBox(height: Sp.xl),
              WpGroup([WpGroupRow('Sign out', onTap: () => _signOut(context))]),
            ],
            const SizedBox(height: Sp.xl),
            WpGroup([
              WpGroupRow(
                'Delete data on this phone',
                icon: WpIcons.delete,
                danger: true,
                subtitle: signedIn
                    ? 'Your account and backup stay safe'
                    : 'Everything Waypoint keeps here',
                onTap: () => deleteDataOnThisPhone(context, deps),
              ),
            ]),
          ],
        );
      },
    );
  }
}
