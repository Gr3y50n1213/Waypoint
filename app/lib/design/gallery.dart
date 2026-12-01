import 'package:material_ui/material_ui.dart';

import 'wp_layout.dart';

import 'wp_controls.dart';

import '../models.dart';
import '../theme.dart';
import 'components.dart';
import 'wp_icons.dart';
import 'wp_snap_sheet.dart';

/// Every token and shared component in one place (spec section 2). Debug builds only; open it
/// from You > Design gallery. Use it to review light and dark, and large text.
class DesignGalleryPage extends StatefulWidget {
  const DesignGalleryPage({super.key});

  @override
  State<DesignGalleryPage> createState() => _DesignGalleryPageState();
}

class _DesignGalleryPageState extends State<DesignGalleryPage> {
  double _scale = 1;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = context.wp;
    final swatches = <(String, Color, Color)>[
      ('bg', c.paper, c.ink),
      ('surface', c.surface, c.ink),
      ('surfaceAlt', c.surfaceAlt, c.ink),
      ('border', c.contour, c.ink),
      ('ink', c.ink, c.paper),
      ('inkMuted', c.inkMuted, c.paper),
      ('accent', c.primary, c.onPrimary),
      ('positive', c.positive, c.paper),
      ('warning', c.warning, c.paper),
      ('danger', c.danger, c.paper),
    ];
    final sample = ActivitySummary(
      name: 'Lunch loop',
      sport: 'run',
      startMs: DateTime.now().millisecondsSinceEpoch - 3600 * 1000,
      pointCount: 6,
      distanceM: 5230,
      elapsedS: 1720,
      movingS: 1680,
      elevationGainM: 42,
      elevationLossM: 40,
      avgHr: 151,
      maxHr: 172,
      avgPower: null,
      distanceSource: 'gps',
      splitsKm: const [],
      records: const [RecordEntry('1 km', 301)],
      quality: const [],
      track: const [
        (48.0, 2.0),
        (48.002, 2.0),
        (48.003, 2.002),
        (48.001, 2.003),
        (48.0, 2.001),
        (48.0, 2.0),
      ],
      charts: const Charts(),
    );
    return MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(textScaler: TextScaler.linear(_scale)),
      child: WpPage(
        title: 'Design gallery',
        maxWidth: 840,
        children: [
          Text('Text size', style: t.textTheme.labelMedium),
          SegmentedButton<double>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: 1, label: Text('100%')),
              ButtonSegment(value: 1.5, label: Text('150%')),
              ButtonSegment(value: 2, label: Text('200%')),
            ],
            selected: {_scale},
            onSelectionChanged: (s) => setState(() => _scale = s.first),
          ),
          const SectionHeader('Colour tokens'),
          Wrap(
            spacing: Sp.s,
            runSpacing: Sp.s,
            children: [
              for (final s in swatches)
                Container(
                  width: 104,
                  padding: const EdgeInsets.all(Sp.s),
                  decoration: BoxDecoration(
                    color: s.$2,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: c.contour),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        s.$1,
                        style: TextStyle(
                          color: s.$3,
                          fontWeight: FontWeight.w700,
                          fontSize: 13,
                        ),
                      ),
                      Text(
                        '${contrastRatio(s.$3, s.$2).toStringAsFixed(1)}:1',
                        style: TextStyle(color: s.$3, fontSize: 12),
                      ),
                    ],
                  ),
                ),
            ],
          ),
          const SectionHeader('Type'),
          Text(
            'Stat hero 56',
            style: t.textTheme.displaySmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          Text('Title large 22', style: t.textTheme.titleLarge),
          Text('Title medium', style: t.textTheme.titleMedium),
          Text(
            'Body text, 16. Real numbers 0123456789 line up.',
            style: t.textTheme.bodyLarge,
          ),
          Text(
            'Small text, 14, for secondary detail.',
            style: t.textTheme.bodySmall,
          ),
          const SectionHeader('Buttons'),
          Wrap(
            spacing: Sp.s,
            runSpacing: Sp.s,
            children: [
              WpButton.primary(onPressed: () {}, child: const Text('Primary')),
              const WpButton.primary(onPressed: null, child: Text('Disabled')),
              WpButton.secondary(
                onPressed: () {},
                child: const Text('Secondary'),
              ),
              WpButton.text(onPressed: () {}, child: const Text('Tertiary')),
              WpButton.primaryIcon(
                onPressed: () {},
                icon: const Icon(WpIcons.share),
                label: const Text('With icon'),
              ),
              WpButton.primary(
                destructive: true,
                onPressed: () {},
                child: const Text('Destructive'),
              ),
            ],
          ),
          const SectionHeader('Choices'),
          Wrap(
            spacing: Sp.s,
            runSpacing: Sp.s,
            children: [
              WpChip(
                label: const Text('Selected'),
                selected: true,
                onSelected: (_) {},
              ),
              WpChip(
                label: const Text('Not selected'),
                selected: false,
                onSelected: (_) {},
              ),
            ],
          ),
          const SizedBox(height: Sp.s),
          SegmentedButton<int>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: 0, label: Text('One')),
              ButtonSegment(value: 1, label: Text('Two')),
              ButtonSegment(value: 2, label: Text('Three')),
            ],
            selected: const {1},
            onSelectionChanged: (_) {},
          ),
          const SizedBox(height: Sp.s),
          const TextField(decoration: InputDecoration(labelText: 'Text field')),
          const SectionHeader('Pills and notices'),
          const Wrap(
            spacing: Sp.s,
            runSpacing: Sp.s,
            children: [
              Pill('Only you', icon: WpIcons.lock),
              Pill('5 km best', icon: WpIcons.trophy, tone: PillTone.positive),
              Pill(
                'Data warning',
                icon: WpIcons.warning,
                tone: PillTone.warning,
              ),
              Pill('Failed', icon: WpIcons.error, tone: PillTone.danger),
              Pill('Selected', tone: PillTone.accent),
            ],
          ),
          const SizedBox(height: Sp.s),
          const NoticeBanner(
            'A warning in plain words, with what to do about it.',
          ),
          const SizedBox(height: Sp.s),
          const NoticeBanner(
            'Saved on this phone.',
            tone: PillTone.positive,
            icon: WpIcons.done,
          ),
          const SizedBox(height: Sp.s),
          const NoticeBanner(
            'Something went wrong, and here is what to try.',
            tone: PillTone.danger,
            icon: WpIcons.error,
          ),
          const SectionHeader('Sports'),
          Wrap(
            spacing: Sp.l,
            runSpacing: Sp.m,
            children: [
              for (final k in sportKeys)
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SportBadge(k),
                    const SizedBox(height: 4),
                    Text(sportLabelForKey(k), style: t.textTheme.labelSmall),
                  ],
                ),
            ],
          ),
          const SectionHeader('Stats'),
          const WpCard(
            child: StatRow([
              StatTile('Distance', '10.42', unit: 'km'),
              StatTile('Time', '52:08'),
              StatTile('Pace', '5:01', unit: '/km'),
            ]),
          ),
          const SectionHeader('Activity card'),
          ActivityCard(summary: sample, imperial: false, onTap: () {}),
          const SectionHeader('Empty state'),
          EmptyState(
            'One honest sentence and at most one action.',
            icon: WpIcons.runGear,
            actionLabel: 'Do the action',
            onAction: () {},
          ),
          const SectionHeader('Snap sheet'),
          const _SnapSheetDemo(),
          const SizedBox(height: Sp.xl),
        ],
      ),
    );
  }
}

/// A small pull-up sheet with three snaps, to try the grab bar, a fling and a tap.
class _SnapSheetDemo extends StatefulWidget {
  const _SnapSheetDemo();

  @override
  State<_SnapSheetDemo> createState() => _SnapSheetDemoState();
}

class _SnapSheetDemoState extends State<_SnapSheetDemo>
    with SingleTickerProviderStateMixin {
  late final WpSnapSheetController _ctl = WpSnapSheetController(
    vsync: this,
    initialIndex: 1,
  );

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const h = 320.0;
    _ctl.attach(const [
      24,
      150,
      270,
    ], reduceMotion: MediaQuery.disableAnimationsOf(context));
    return ClipRRect(
      borderRadius: BorderRadius.circular(Rad.card),
      child: SizedBox(
        height: h,
        child: Stack(
          children: [
            Positioned.fill(child: ColoredBox(color: context.wp.surfaceAlt)),
            WpSnapSheet(
              controller: _ctl,
              height: h - 24,
              stateLabels: const ['Expanded', 'Default', 'Collapsed'],
              child: ListView(
                padding: const EdgeInsets.all(Sp.l),
                children: [
                  for (var i = 1; i <= 8; i++)
                    Padding(
                      padding: const EdgeInsets.only(bottom: Sp.s),
                      child: Text('Row $i'),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
