import 'package:flutter/widgets.dart';

// Sport icons (owner's choice 2026-11-12: Material solid pictograms). Fonts WaypointSport and
// WaypointSportBold, built by tools/sport_icons.py from Google's Material Symbols (Apache
// License 2.0, assets/fonts/MATERIAL-SYMBOLS-LICENSE.txt), plus the sports Material has no icon
// for, drawn in its style. Regular at rest, bold for a chosen or starred sport. Code points
// from 0xF200. Generated from the tool's list; keep them in step.

const _sport = 'WaypointSport';
const _sportBold = 'WaypointSportBold';

class WpSportIcons {
  static const IconData run = IconData(0xF200, fontFamily: _sport);
  static const IconData runFigure = IconData(0xF201, fontFamily: _sport);
  static const IconData walk = IconData(0xF202, fontFamily: _sport);
  static const IconData hike = IconData(0xF203, fontFamily: _sport);
  static const IconData ride = IconData(0xF204, fontFamily: _sport);
  static const IconData rideFigure = IconData(0xF205, fontFamily: _sport);
  static const IconData swim = IconData(0xF206, fontFamily: _sport);
  static const IconData strength = IconData(0xF207, fontFamily: _sport);
  static const IconData yoga = IconData(0xF208, fontFamily: _sport);
  static const IconData other = IconData(0xF209, fontFamily: _sport);
  static const IconData wheelchair = IconData(0xF20A, fontFamily: _sport);
  static const IconData inlineSkate = IconData(0xF20B, fontFamily: _sport);
  static const IconData rowing = IconData(0xF20C, fontFamily: _sport);
  static const IconData kayak = IconData(0xF20D, fontFamily: _sport);
  static const IconData surf = IconData(0xF20E, fontFamily: _sport);
  static const IconData skiAlpine = IconData(0xF20F, fontFamily: _sport);
  static const IconData snowboard = IconData(0xF210, fontFamily: _sport);
  static const IconData snowshoe = IconData(0xF211, fontFamily: _sport);
  static const IconData iceSkate = IconData(0xF212, fontFamily: _sport);
  static const IconData hiit = IconData(0xF213, fontFamily: _sport);
  static const IconData circuit = IconData(0xF214, fontFamily: _sport);
  static const IconData stretching = IconData(0xF215, fontFamily: _sport);
  static const IconData soccer = IconData(0xF216, fontFamily: _sport);
  static const IconData basketball = IconData(0xF217, fontFamily: _sport);
  static const IconData tennis = IconData(0xF218, fontFamily: _sport);
  static const IconData volleyball = IconData(0xF219, fontFamily: _sport);
  static const IconData golf = IconData(0xF21A, fontFamily: _sport);
  static const IconData martialArts = IconData(0xF21B, fontFamily: _sport);
  static const IconData boxing = IconData(0xF21C, fontFamily: _sport);
  static const IconData vr = IconData(0xF21D, fontFamily: _sport);
  static const IconData skiXc = IconData(0xF240, fontFamily: _sport);
  static const IconData stairStepper = IconData(0xF241, fontFamily: _sport);
  static const IconData canoe = IconData(0xF242, fontFamily: _sport);
  static const IconData paddleBoard = IconData(0xF243, fontFamily: _sport);
  static const IconData indoorRower = IconData(0xF244, fontFamily: _sport);
  static const IconData elliptical = IconData(0xF245, fontFamily: _sport);
  static const IconData pilates = IconData(0xF246, fontFamily: _sport);
  static const IconData dance = IconData(0xF247, fontFamily: _sport);
  static const IconData climbing = IconData(0xF248, fontFamily: _sport);
  static const IconData bouldering = IconData(0xF249, fontFamily: _sport);
  static const IconData pickleball = IconData(0xF24A, fontFamily: _sport);
  static const IconData badminton = IconData(0xF24B, fontFamily: _sport);

  /// The icon the sport table names (sports_data.dart `icon`).
  static IconData? byName(String name) => _byName[name];

  static const Map<String, IconData> _byName = {
    'run': run,
    'runFigure': runFigure,
    'walk': walk,
    'hike': hike,
    'ride': ride,
    'rideFigure': rideFigure,
    'swim': swim,
    'strength': strength,
    'yoga': yoga,
    'other': other,
    'wheelchair': wheelchair,
    'inlineSkate': inlineSkate,
    'rowing': rowing,
    'kayak': kayak,
    'surf': surf,
    'skiAlpine': skiAlpine,
    'snowboard': snowboard,
    'snowshoe': snowshoe,
    'iceSkate': iceSkate,
    'hiit': hiit,
    'circuit': circuit,
    'stretching': stretching,
    'soccer': soccer,
    'basketball': basketball,
    'tennis': tennis,
    'volleyball': volleyball,
    'golf': golf,
    'martialArts': martialArts,
    'boxing': boxing,
    'vr': vr,
    'skiXc': skiXc,
    'stairStepper': stairStepper,
    'canoe': canoe,
    'paddleBoard': paddleBoard,
    'indoorRower': indoorRower,
    'elliptical': elliptical,
    'pilates': pilates,
    'dance': dance,
    'climbing': climbing,
    'bouldering': bouldering,
    'pickleball': pickleball,
    'badminton': badminton,
  };

  /// Whether [icon] is one of these.
  static bool owns(IconData icon) =>
      icon.fontFamily == _sport || icon.fontFamily == _sportBold;

  /// The bold weight (Material's 700) of one of these; constant so release builds can keep
  /// only the glyphs used.
  static IconData bold(IconData icon) =>
      icon.fontFamily == _sport ? (_bold[icon.codePoint] ?? icon) : icon;

  static const Map<int, IconData> _bold = {
    0xF200: IconData(0xF200, fontFamily: _sportBold),
    0xF201: IconData(0xF201, fontFamily: _sportBold),
    0xF202: IconData(0xF202, fontFamily: _sportBold),
    0xF203: IconData(0xF203, fontFamily: _sportBold),
    0xF204: IconData(0xF204, fontFamily: _sportBold),
    0xF205: IconData(0xF205, fontFamily: _sportBold),
    0xF206: IconData(0xF206, fontFamily: _sportBold),
    0xF207: IconData(0xF207, fontFamily: _sportBold),
    0xF208: IconData(0xF208, fontFamily: _sportBold),
    0xF209: IconData(0xF209, fontFamily: _sportBold),
    0xF20A: IconData(0xF20A, fontFamily: _sportBold),
    0xF20B: IconData(0xF20B, fontFamily: _sportBold),
    0xF20C: IconData(0xF20C, fontFamily: _sportBold),
    0xF20D: IconData(0xF20D, fontFamily: _sportBold),
    0xF20E: IconData(0xF20E, fontFamily: _sportBold),
    0xF20F: IconData(0xF20F, fontFamily: _sportBold),
    0xF210: IconData(0xF210, fontFamily: _sportBold),
    0xF211: IconData(0xF211, fontFamily: _sportBold),
    0xF212: IconData(0xF212, fontFamily: _sportBold),
    0xF213: IconData(0xF213, fontFamily: _sportBold),
    0xF214: IconData(0xF214, fontFamily: _sportBold),
    0xF215: IconData(0xF215, fontFamily: _sportBold),
    0xF216: IconData(0xF216, fontFamily: _sportBold),
    0xF217: IconData(0xF217, fontFamily: _sportBold),
    0xF218: IconData(0xF218, fontFamily: _sportBold),
    0xF219: IconData(0xF219, fontFamily: _sportBold),
    0xF21A: IconData(0xF21A, fontFamily: _sportBold),
    0xF21B: IconData(0xF21B, fontFamily: _sportBold),
    0xF21C: IconData(0xF21C, fontFamily: _sportBold),
    0xF21D: IconData(0xF21D, fontFamily: _sportBold),
    0xF240: IconData(0xF240, fontFamily: _sportBold),
    0xF241: IconData(0xF241, fontFamily: _sportBold),
    0xF242: IconData(0xF242, fontFamily: _sportBold),
    0xF243: IconData(0xF243, fontFamily: _sportBold),
    0xF244: IconData(0xF244, fontFamily: _sportBold),
    0xF245: IconData(0xF245, fontFamily: _sportBold),
    0xF246: IconData(0xF246, fontFamily: _sportBold),
    0xF247: IconData(0xF247, fontFamily: _sportBold),
    0xF248: IconData(0xF248, fontFamily: _sportBold),
    0xF249: IconData(0xF249, fontFamily: _sportBold),
    0xF24A: IconData(0xF24A, fontFamily: _sportBold),
    0xF24B: IconData(0xF24B, fontFamily: _sportBold),
  };
}
