import 'package:material_ui/material_ui.dart';

import 'deps.dart';
import 'design/components.dart';
import 'design/wp_connected.dart';
import 'design/wp_controls.dart';
import 'design/wp_icons.dart';
import 'design/wp_layout.dart';
import 'theme.dart';

/// What voice cues say and when (polish pass 1.8). Kept as one setting ("voice") and sent to the
/// recording at its start; the phone reads it in VoiceCues.kt (VoiceOptions), which must agree
/// with [encode]. Each sport still turns cues on or off in its options on Record.
@immutable
class VoiceSettings {
  const VoiceSettings({this.often = 1, this.rate = 1, this.flags = all});

  /// 0 every half unit, 1 every unit, 2 every two units, 3 every 5 minutes, 4 every 10.
  final int often;

  /// 0 slower, 1 normal, 2 faster.
  final int rate;
  final int flags;

  static const time = 1;
  static const split = 2;
  static const pace = 4;
  static const hr = 8;
  static const startStop = 16;
  static const pause = 32;
  static const laps = 64;
  static const route = 128;
  static const intervals = 256;
  static const all = 511;

  bool has(int flag) => flags & flag != 0;

  VoiceSettings copyWith({int? often, int? rate, int? flags}) => VoiceSettings(
    often: often ?? this.often,
    rate: rate ?? this.rate,
    flags: flags ?? this.flags,
  );

  VoiceSettings turned(int flag, bool on) =>
      copyWith(flags: on ? flags | flag : flags & ~flag);

  /// "o1;r1;f511".
  String encode() => 'o$often;r$rate;f$flags';

  static VoiceSettings decode(String? s) {
    var v = const VoiceSettings();
    for (final part in (s ?? '').split(';')) {
      if (part.length < 2) continue;
      final n = int.tryParse(part.substring(1));
      if (n == null) continue;
      v = switch (part[0]) {
        'o' => v.copyWith(often: n.clamp(0, 4)),
        'r' => v.copyWith(rate: n.clamp(0, 2)),
        'f' => v.copyWith(flags: n & all),
        _ => v,
      };
    }
    return v;
  }

  /// "Every mile", "Every 5 minutes".
  String when(bool imperial) {
    final u = imperial ? 'mile' : 'kilometre';
    return switch (often) {
      0 => 'Every half $u',
      2 => 'Every 2 ${u}s',
      3 => 'Every 5 minutes',
      4 => 'Every 10 minutes',
      _ => 'Every $u',
    };
  }

  /// What a cue would say, as on the phone: "Mile 3 in 27 minutes 40. Last mile, 9 minutes 5.
  /// Average pace, 9 13 a mile. Heart rate 148."
  String sample(bool imperial) {
    final u = imperial ? 'mile' : 'kilometre';
    final first = switch (often) {
      0 => '2.5 ${u}s in 23 minutes 6.',
      2 => '${u[0].toUpperCase()}${u.substring(1)} 4 in 36 minutes 52.',
      3 => '25 minutes. 2.7 ${u}s so far.',
      4 => '30 minutes. 3.3 ${u}s so far.',
      _ => '${u[0].toUpperCase()}${u.substring(1)} 3 in 27 minutes 40.',
    };
    final last = switch (often) {
      0 => 'Last half $u, 4 minutes 31.',
      2 => 'Last 2 ${u}s, 18 minutes 20.',
      3 => 'Last 5 minutes, 0.55 ${u}s.',
      4 => 'Last 10 minutes, 1.1 ${u}s.',
      _ => 'Last $u, 9 minutes 5.',
    };
    final parts = [
      if (has(time)) first,
      if (has(split)) last,
      if (has(pace)) 'Average pace, 9 13 a $u.',
      if (has(hr)) 'Heart rate 148.',
    ];
    return parts.isEmpty
        ? 'Nothing is said at each update. Turn something on under What to say.'
        : parts.join(' ');
  }

  @override
  bool operator ==(Object other) =>
      other is VoiceSettings &&
      other.often == often &&
      other.rate == rate &&
      other.flags == flags;

  @override
  int get hashCode => Object.hash(often, rate, flags);
}

/// Settings, Voice cues: how often, what to say, what else to tell, the voice speed, a sample in
/// the phone's own voice, and which voice that is.
class VoiceCuesPage extends StatefulWidget {
  const VoiceCuesPage({super.key, required this.deps});
  final AppDeps deps;

  @override
  State<VoiceCuesPage> createState() => _VoiceCuesPageState();
}

class _VoiceCuesPageState extends State<VoiceCuesPage> {
  String? _voice;

  @override
  void initState() {
    super.initState();
    widget.deps.phone.voiceInfo().then((v) {
      if (mounted) setState(() => _voice = v);
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.deps.settings,
    builder: (context, _) {
      final c = context.wp;
      final s = widget.deps.settings;
      final v = s.voice;
      final imp = s.imperial;
      void set(VoiceSettings n) => s.voice = n;
      Widget flag(int f, String title, String subtitle) => WpGroupSwitch(
        title,
        subtitle: subtitle,
        value: v.has(f),
        onChanged: (on) => set(v.turned(f, on)),
      );
      final unit = imp ? 'mi' : 'km';
      return WpPage(
        title: 'Voice cues',
        children: [
          Text(
            'Spoken updates while you record. Music gets quieter while a cue plays, and nothing is said during a phone call. Each sport turns cues on or off in its options on Record.',
            style: TextStyle(fontSize: 15, color: c.inkMuted),
          ),
          const SizedBox(height: Sp.l),
          WpCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'What you will hear',
                  style: TextStyle(fontSize: 13, color: c.inkMuted),
                ),
                const SizedBox(height: Sp.xs),
                Text(
                  v.sample(imp),
                  style: TextStyle(fontSize: 16, height: 1.35, color: c.ink),
                ),
                const SizedBox(height: Sp.m),
                WpButton.tonal(
                  onPressed: () =>
                      widget.deps.phone.voiceSample(v.sample(imp), v.rate),
                  child: const Text('Hear a sample'),
                ),
              ],
            ),
          ),
          const SizedBox(height: Sp.l),
          const WpGroupLabel('How often'),
          WpConnectedChoice<int>(
            choices: [
              WpChoice(0, '½ $unit'),
              WpChoice(1, '1 $unit'),
              WpChoice(2, '2 $unit'),
              const WpChoice(3, '5 min'),
              const WpChoice(4, '10 min'),
            ],
            selected: v.often,
            onChanged: (o) => set(v.copyWith(often: o)),
          ),
          const SizedBox(height: Sp.xs),
          Text(v.when(imp), style: TextStyle(fontSize: 13, color: c.inkMuted)),
          const SizedBox(height: Sp.l),
          const WpGroupLabel('What to say'),
          WpGroup([
            flag(
              VoiceSettings.time,
              'Distance and time',
              'Where you are and how long it took',
            ),
            flag(
              VoiceSettings.split,
              'Last split',
              'Your time for the last stretch',
            ),
            flag(VoiceSettings.pace, 'Average pace', 'Speed for rides'),
            flag(VoiceSettings.hr, 'Heart rate', 'When a sensor is connected'),
          ]),
          const SizedBox(height: Sp.l),
          const WpGroupLabel('Also tell me'),
          WpGroup([
            flag(
              VoiceSettings.startStop,
              'Started and finished',
              'A short line when recording begins and ends',
            ),
            flag(
              VoiceSettings.pause,
              'Paused and resumed',
              'Also when auto-pause stops the clock',
            ),
            flag(VoiceSettings.laps, 'Laps', 'Lap 2, 4 minutes 58'),
            flag(
              VoiceSettings.route,
              'Route: turns and off route',
              'Each turn on a route you follow, and when you leave it or are back',
            ),
            flag(
              VoiceSettings.intervals,
              'Interval countdown',
              '10 seconds before each timed interval ends',
            ),
          ]),
          const SizedBox(height: Sp.l),
          const WpGroupLabel('Voice'),
          WpConnectedChoice<int>(
            choices: const [
              WpChoice(0, 'Slower'),
              WpChoice(1, 'Normal'),
              WpChoice(2, 'Faster'),
            ],
            selected: v.rate,
            onChanged: (r) => set(v.copyWith(rate: r)),
          ),
          const SizedBox(height: Sp.m),
          WpGroup([
            WpGroupRow(
              _voice ?? 'The phone’s own voice',
              subtitle:
                  'The best voice on this phone that works without signal.',
              icon: WpIcons.soundOn,
            ),
          ]),
          const SizedBox(height: Sp.s),
          Text(
            'Sounds robotic? Phones differ. Google’s free voices sound much better: phone Settings, Text-to-speech, Google, then install the voice data for your language.',
            style: TextStyle(fontSize: 13, color: c.inkMuted),
          ),
        ],
      );
    },
  );
}
