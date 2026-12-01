import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';

import 'deps.dart';
import 'design/wp_icons.dart';
import 'design/wp_layout.dart';
import 'design/wp_palette.dart';
import 'design/wp_press.dart';
import 'design/wp_haptics.dart';
import 'theme.dart';

/// Appearance: light, dark or the phone's choice; the accent colour the whole app is built from
/// (with a live sample so the choice is seen before it is felt); the app and sport icons. The
/// streak goal and the first day of the week are in Settings, Preferences (they are not looks).
class AppearancePage extends StatelessWidget {
  const AppearancePage({super.key, required this.deps});
  final AppDeps deps;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: deps.settings,
      builder: (context, _) {
        final s = deps.settings;
        final dark = Theme.of(context).brightness == Brightness.dark;
        return WpPage(
          title: 'Appearance',
          children: [
            const WpGroupLabel('Theme'),
            Row(
              children: [
                for (final (mode, label, icon) in [
                  (ThemeMode.system, 'System', WpIcons.themeSystem),
                  (ThemeMode.light, 'Light', WpIcons.sun),
                  (ThemeMode.dark, 'Dark', WpIcons.moon),
                ]) ...[
                  if (mode != ThemeMode.system) const SizedBox(width: 6),
                  Expanded(
                    child: _ThemeTile(
                      label: label,
                      icon: icon,
                      on: s.themeMode == mode,
                      onTap: () => s.themeMode = mode,
                    ),
                  ),
                ],
              ],
            ),
            const WpGroupLabel('Accent colour'),
            LayoutBuilder(
              builder: (context, box) {
                final w = (box.maxWidth - 3 * 6) / 4;
                return Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final a in WpAccent.all)
                      SizedBox(
                        width: w,
                        child: _AccentTile(
                          accent: a,
                          on: s.accent.name == a.name,
                          dark: dark,
                          onTap: () => s.accent = a,
                        ),
                      ),
                  ],
                );
              },
            ),
            const SizedBox(height: Sp.l),
            _Sample(
              palette: WpPalette.of(s.accent, Theme.of(context).brightness),
            ),
            // ADR 0020. iPhone needs its own alternate icons first; until then, Android only.
            if (defaultTargetPlatform == TargetPlatform.android) ...[
              const SizedBox(height: Sp.l),
              WpGroup([
                WpGroupSwitch(
                  'App icon in your colour',
                  subtitle: s.iconAccent
                      ? 'The home-screen icon is ${s.accent.name.toLowerCase()}. Some phones '
                            'move it to the app list when it changes.'
                      : 'Off: black on white. Some phones move the icon to the app list when '
                            'it changes.',
                  icon: WpIcons.palette,
                  value: s.iconAccent,
                  onChanged: (v) => s.iconAccent = v,
                ),
              ]),
            ],
            const WpGroupLabel('Icons'),
            WpGroup([
              WpGroupSwitch(
                'Figure sport icons',
                subtitle:
                    'A runner, rider and walker instead of the gear icons',
                icon: WpIcons.run,
                value: s.figureSports,
                onChanged: (v) => s.figureSports = v,
              ),
            ]),
            const SizedBox(height: Sp.xl),
          ],
        );
      },
    );
  }
}

class _ThemeTile extends StatelessWidget {
  const _ThemeTile({
    required this.label,
    required this.icon,
    required this.on,
    required this.onTap,
  });
  final String label;
  final IconData icon;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    return Semantics(
      button: true,
      selected: on,
      label: label,
      excludeSemantics: true,
      onTap: onTap,
      child: WpPress(
        haptic: WpHaptic.select,
        scale: 0.97,
        onTap: onTap,
        child: Container(
          height: 88,
          decoration: BoxDecoration(
            color: on ? c.selected : null,
            borderRadius: BorderRadius.circular(on ? 40 : Rad.field),
            border: on ? null : Border.all(color: c.outline, width: 1.5),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 28, color: on ? c.onSelected : c.ink),
              const SizedBox(height: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                  color: on ? c.onSelected : c.ink,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AccentTile extends StatelessWidget {
  const _AccentTile({
    required this.accent,
    required this.on,
    required this.dark,
    required this.onTap,
  });
  final WpAccent accent;
  final bool on;
  final bool dark;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final p = WpPalette.of(accent, dark ? Brightness.dark : Brightness.light);
    return Semantics(
      button: true,
      selected: on,
      label: '${accent.name}${on ? ', chosen' : ''}',
      excludeSemantics: true,
      onTap: onTap,
      child: WpPress(
        haptic: WpHaptic.select,
        scale: 0.96,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            color: on ? c.surface : null,
            borderRadius: BorderRadius.circular(Rad.field + 4),
            border: on ? Border.all(color: c.outline, width: 2) : null,
          ),
          child: Column(
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  color: p.primary,
                  shape: BoxShape.circle,
                ),
                alignment: Alignment.center,
                child: on
                    ? Icon(WpIcons.check, color: p.onPrimary, size: 28)
                    : null,
              ),
              const SizedBox(height: 6),
              Text(
                accent.name.replaceFirst('Trail o', 'O'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: c.ink,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A live sample of the colours in use, so a choice is judged on real controls.
class _Sample extends StatelessWidget {
  const _Sample({required this.palette});
  final WpPalette palette;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final p = palette;
    final button = contrastRatio(p.onPrimary, p.primary);
    final chip = contrastRatio(p.onSelected, p.selected);
    Widget pill(String text, Color fill, Color ink) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 16),
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(Rad.pill),
      ),
      child: Text(
        text,
        style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: ink),
      ),
    );
    return ExcludeSemantics(
      child: Container(
        padding: const EdgeInsets.all(Sp.l),
        decoration: c.card(),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                pill('Start', p.primary, p.onPrimary),
                pill('Selected', p.selected, p.onSelected),
              ],
            ),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              decoration: BoxDecoration(
                color: c.surfaceAlt,
                borderRadius: BorderRadius.circular(Rad.pill),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: p.primary,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'GPS ready',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                      color: c.ink,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: Sp.l),
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: LinearProgressIndicator(
                value: 0.58,
                minHeight: 14,
                color: p.primary,
                backgroundColor: c.surfaceAlt,
              ),
            ),
            const SizedBox(height: Sp.l),
            Row(
              children: [
                // A picture of a switch, not one to press.
                IgnorePointer(child: Switch(value: true, onChanged: (_) {})),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'Switch on',
                    style: TextStyle(
                      fontSize: 19,
                      fontWeight: FontWeight.w600,
                      color: c.ink,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              button >= 4.5 && chip >= 4.5
                  ? 'Text on buttons and chips is easy to read in this colour.'
                  : 'Text on buttons may be hard to read in this colour.',
              style: TextStyle(fontSize: 15, color: c.inkMuted),
            ),
          ],
        ),
      ),
    );
  }
}
