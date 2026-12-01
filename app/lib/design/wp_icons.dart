import 'package:flutter/widgets.dart';

import '../sport_def.dart';
import 'wp_sport_icons.dart';

// The app's icons (style guide "Icons and symbols"): Phosphor (MIT licence,
// assets/fonts/PHOSPHOR-LICENSE.txt), regular weight at rest and the filled weight for the
// active or chosen state. The two icon fonts are bundled from phosphor-icons; the code points
// come from the phosphor_flutter 2.1.0 tables (that package itself no longer builds, as
// IconData became final). Kept by hand; screens use these names only, so the set can change in
// one place.

const _regular = 'Phosphor';
const _fill = 'PhosphorFill';
const _boldFamily = 'PhosphorBold';

class WpIcons {
  /// Phosphor "pulse": an activity in general (Run has its own gear icon now).
  static const IconData activities = IconData(0xe000, fontFamily: _regular);

  /// Sport icons are the sport's gear by default (ADR 0007) and stick figures when the person
  /// picks them in Settings. [figureSports] is set from there.
  static bool figureSports = false;

  /// Phosphor "sneakerMove", "footprints", "boot", "swimmingPool", "flowerLotus": the gear set.
  static const IconData runGear = IconData(0xed60, fontFamily: _regular);
  static const IconData walkGear = IconData(0xea88, fontFamily: _regular);
  static const IconData hikeGear = IconData(0xecca, fontFamily: _regular);
  static const IconData swimGear = IconData(0xecb6, fontFamily: _regular);
  static const IconData yogaGear = IconData(0xe6cc, fontFamily: _regular);

  /// The icon for a sport key: its Material sport pictogram (WpSportIcons, owner's choice
  /// 2026-11-12). Run and Ride show their gear (a running shoe, a bike) unless the person chose
  /// figures in Settings. Unknown keys: [activities].
  static IconData sport(String key) {
    if (figureSports) {
      final f = _figures[key];
      if (f != null) return f;
    }
    return byName(sportByKey(key).icon) ?? activities;
  }

  static const Map<String, IconData> _figures = {
    'run': WpSportIcons.runFigure,
    'ride': WpSportIcons.rideFigure,
  };

  /// A sport icon by the name the sport table gives it.
  static IconData? byName(String name) => WpSportIcons.byName(name);

  /// Phosphor "wheelchair": a sport's gear.
  static const IconData wheelchair = IconData(0xe4e8, fontFamily: _regular);

  /// Phosphor "soccerBall": a sport's gear.
  static const IconData soccer = IconData(0xe716, fontFamily: _regular);

  /// Phosphor "basketball": a sport's gear.
  static const IconData basketball = IconData(0xe724, fontFamily: _regular);

  /// Phosphor "racquet": a sport's gear.
  static const IconData tennis = IconData(0xee02, fontFamily: _regular);

  /// Phosphor "volleyball": a sport's gear.
  static const IconData volleyball = IconData(0xe726, fontFamily: _regular);

  /// Phosphor "golf": a sport's gear.
  static const IconData golf = IconData(0xea3e, fontFamily: _regular);

  /// Phosphor "boxingGlove": a sport's gear.
  static const IconData boxing = IconData(0xea36, fontFamily: _regular);

  /// Phosphor "timer": a sport's gear.
  static const IconData otherGear = IconData(0xe492, fontFamily: _regular);

  /// Phosphor "personSimpleSki" and "personSimpleSnowboard": downhill skiing and snowboarding.
  static const IconData skiAlpine = IconData(0xe71c, fontFamily: _regular);
  static const IconData snowboard = IconData(0xe71e, fontFamily: _regular);

  /// Phosphor "star", filled: a starred sport.
  static const IconData starFilled = IconData(0xe46a, fontFamily: _fill);

  /// Phosphor "plus".
  static const IconData add = IconData(0xe3d4, fontFamily: _regular);

  /// Phosphor "trendUp".
  static const IconData trendUp = IconData(0xe4ae, fontFamily: _regular);

  /// Phosphor "trendDown".
  static const IconData trendDown = IconData(0xe4ac, fontFamily: _regular);

  /// Phosphor "minus".
  static const IconData remove = IconData(0xe32a, fontFamily: _regular);

  /// Phosphor "bell".
  static const IconData alerts = IconData(0xe0ce, fontFamily: _regular);

  /// Phosphor "arrowLeft".
  static const IconData back = IconData(0xe058, fontFamily: _regular);

  /// Phosphor "arrowClockwise": turn a picture a quarter.
  static const IconData rotate = IconData(0xe036, fontFamily: _regular);

  /// Phosphor "caretLeft".
  static const IconData backChevron = IconData(0xe138, fontFamily: _regular);

  /// Phosphor "chartBar".
  static const IconData bars = IconData(0xe150, fontFamily: _regular);

  /// Phosphor "batteryFull".
  static const IconData batteryFull = IconData(0xe0c0, fontFamily: _regular);

  /// Phosphor "batteryWarning".
  static const IconData batteryLow = IconData(0xe0c8, fontFamily: _regular);

  /// Phosphor "bluetooth".
  static const IconData bluetooth = IconData(0xe0da, fontFamily: _regular);

  /// Phosphor "bluetoothSlash".
  static const IconData bluetoothOff = IconData(0xe0de, fontFamily: _regular);

  /// Phosphor "calendarBlank".
  static const IconData calendar = IconData(0xe10a, fontFamily: _regular);

  /// Phosphor "chartLine".
  static const IconData chart = IconData(0xe154, fontFamily: _regular);

  /// Phosphor "check".
  static const IconData check = IconData(0xe182, fontFamily: _regular);

  /// Phosphor "handsClapping".
  static const IconData cheer = IconData(0xe6a0, fontFamily: _regular);

  /// Phosphor "listBullets": the data page.
  static const IconData list = IconData(0xe2f2, fontFamily: _regular);

  /// Phosphor "flagCheckered": Finish.
  static const IconData finishFlag = IconData(0xea38, fontFamily: _regular);

  /// Phosphor "caretRight".
  static const IconData chevronRight = IconData(0xe13a, fontFamily: _regular);

  /// Phosphor "mountains".
  static const IconData climb = IconData(0xe7ae, fontFamily: _regular);

  /// Phosphor "x".
  static const IconData close = IconData(0xe4f6, fontFamily: _regular);

  /// Phosphor "usersThree".
  static const IconData club = IconData(0xe68e, fontFamily: _regular);

  /// Phosphor "chatCircle".
  static const IconData comment = IconData(0xe168, fontFamily: _regular);

  /// Phosphor "copy".
  static const IconData copy = IconData(0xe1ca, fontFamily: _regular);

  /// Phosphor "trash".
  static const IconData delete = IconData(0xe4a6, fontFamily: _regular);

  /// Phosphor "path".
  static const IconData distance = IconData(0xe39c, fontFamily: _regular);

  /// Phosphor "checkCircle".
  static const IconData done = IconData(0xe184, fontFamily: _regular);

  /// Phosphor "circle".
  static const IconData dot = IconData(0xe18a, fontFamily: _regular);

  /// Phosphor "pencilSimple".
  static const IconData edit = IconData(0xe3b4, fontFamily: _regular);

  /// Phosphor "scissors", "arrowsSplit", "arrowsMerge", "ruler": the Edit page's tools (cut
  /// the start or end, split in two, join with another, correct the distance).
  static const IconData cut = IconData(0xeae0, fontFamily: _regular);
  static const IconData split = IconData(0xed3c, fontFamily: _regular);
  static const IconData join = IconData(0xed3e, fontFamily: _regular);
  static const IconData measure = IconData(0xe6b8, fontFamily: _regular);

  /// Phosphor "warningCircle".
  static const IconData error = IconData(0xe4e2, fontFamily: _regular);

  /// Phosphor "caretDown".
  static const IconData expand = IconData(0xe136, fontFamily: _regular);

  /// Phosphor "house".
  static const IconData feed = IconData(0xe2c2, fontFamily: _regular);

  /// Phosphor "fileText".
  static const IconData file = IconData(0xe23a, fontFamily: _regular);

  /// Phosphor "slidersHorizontal".
  static const IconData filters = IconData(0xe434, fontFamily: _regular);

  /// Phosphor "userFocus".
  static const IconData findPeople = IconData(0xe6fc, fontFamily: _regular);

  /// Phosphor "flag".
  static const IconData flag = IconData(0xe244, fontFamily: _regular);

  /// Phosphor "caretRight".
  static const IconData forward = IconData(0xe13a, fontFamily: _regular);

  /// Phosphor "heart".
  static const IconData heart = IconData(0xe2a8, fontFamily: _regular);

  /// Phosphor "heartbeat".
  static const IconData heartRate = IconData(0xe2ac, fontFamily: _regular);

  /// Phosphor "personSimpleHike".
  static const IconData hike = IconData(0xed54, fontFamily: _regular);

  /// Phosphor "info".
  static const IconData info = IconData(0xe2ce, fontFamily: _regular);

  /// Phosphor "stack".
  static const IconData layers = IconData(0xe466, fontFamily: _regular);

  /// Phosphor "shieldCheck": private, locked with a key (used wherever something is encrypted).
  static const IconData lock = IconData(0xe40c, fontFamily: _regular);

  /// Phosphor "calendarCheck": the Log tab, your training calendar.
  static const IconData log = IconData(0xe7b4, fontFamily: _regular);

  /// Phosphor "mapTrifold".
  static const IconData map = IconData(0xe31a, fontFamily: _regular);

  /// Phosphor "medal".
  static const IconData medal = IconData(0xe320, fontFamily: _regular);

  /// Phosphor "dotsThreeVertical".
  static const IconData more = IconData(0xe208, fontFamily: _regular);

  /// Phosphor "dotsThree".
  static const IconData moreHorizontal = IconData(0xe1fe, fontFamily: _regular);

  /// Phosphor "gpsFix".
  static const IconData myLocation = IconData(0xedd6, fontFamily: _regular);

  /// Phosphor "cloudSlash".
  static const IconData offline = IconData(0xe1b6, fontFamily: _regular);

  /// Phosphor "gauge".
  static const IconData pace = IconData(0xe628, fontFamily: _regular);

  /// Phosphor "pause".
  static const IconData pause = IconData(0xe39e, fontFamily: _regular);

  /// Phosphor "pauseCircle".
  static const IconData paused = IconData(0xe3a0, fontFamily: _regular);

  /// Phosphor "user".
  static const IconData person = IconData(0xe4c2, fontFamily: _regular);

  /// Phosphor "userCircle": the You tab.
  static const IconData you = IconData(0xe4c4, fontFamily: _regular);

  /// Phosphor "userMinus".
  static const IconData personOff = IconData(0xe4ce, fontFamily: _regular);

  /// The plain figure in a profile picture with no photo.
  static const IconData personFilled = IconData(0xe4c2, fontFamily: _fill);

  /// Phosphor "image".
  static const IconData photo = IconData(0xe2ca, fontFamily: _regular);

  /// Phosphor "pushPin".
  static const IconData pin = IconData(0xe3e2, fontFamily: _regular);

  /// Phosphor "mapPin".
  static const IconData place = IconData(0xe316, fontFamily: _regular);

  /// Phosphor "play".
  static const IconData play = IconData(0xe3d0, fontFamily: _regular);

  /// Phosphor "globeHemisphereWest".
  static const IconData public = IconData(0xe28c, fontFamily: _regular);

  /// Phosphor "qrCode".
  static const IconData qr = IconData(0xe3e6, fontFamily: _regular);

  /// Phosphor "record".
  static const IconData record = IconData(0xe3ee, fontFamily: _regular);

  /// Phosphor "arrowCounterClockwise".
  static const IconData restore = IconData(0xe038, fontFamily: _regular);

  /// Phosphor "bicycle".
  static const IconData ride = IconData(0xe0d6, fontFamily: _regular);

  /// Phosphor "personSimpleRun".
  static const IconData run = IconData(0xe730, fontFamily: _regular);

  /// Phosphor "bookmarkSimple".
  static const IconData save = IconData(0xe0ea, fontFamily: _regular);

  /// Phosphor "scan".
  static const IconData scan = IconData(0xebb6, fontFamily: _regular);

  /// Phosphor "magnifyingGlass".
  static const IconData search = IconData(0xe30c, fontFamily: _regular);

  /// Phosphor "paperPlaneTilt".
  static const IconData send = IconData(0xe398, fontFamily: _regular);

  /// Phosphor "checks".
  static const IconData sent = IconData(0xe53a, fontFamily: _regular);

  /// Phosphor "shareNetwork".
  static const IconData share = IconData(0xe408, fontFamily: _regular);

  /// Phosphor "shieldWarning".
  static const IconData shieldWarning = IconData(0xe412, fontFamily: _regular);

  /// Phosphor "stop".
  static const IconData stop = IconData(0xe46c, fontFamily: _regular);

  /// Phosphor "fire".
  static const IconData streak = IconData(0xe242, fontFamily: _regular);

  /// Phosphor "personSimpleSwim".
  static const IconData swim = IconData(0xe736, fontFamily: _regular);

  /// Phosphor "clock".
  static const IconData time = IconData(0xe19a, fontFamily: _regular);

  /// Phosphor "timer".
  static const IconData timer = IconData(0xe492, fontFamily: _regular);

  /// Phosphor "trophy".
  static const IconData trophy = IconData(0xe67e, fontFamily: _regular);

  /// Phosphor "linkBreak".
  static const IconData unlink = IconData(0xe2e4, fontFamily: _regular);

  /// Phosphor "uploadSimple".
  static const IconData upload = IconData(0xe4c0, fontFamily: _regular);

  /// Phosphor "personSimpleWalk".
  static const IconData walk = IconData(0xe73a, fontFamily: _regular);

  /// Phosphor "warning".
  static const IconData warning = IconData(0xe4e0, fontFamily: _regular);

  /// Phosphor "barbell".
  static const IconData workout = IconData(0xe0b6, fontFamily: _regular);

  /// Phosphor "personSimpleTaiChi".
  static const IconData yoga = IconData(0xed5c, fontFamily: _regular);

  /// Phosphor "speakerHigh": video sound on.
  static const IconData soundOn = IconData(0xe44a, fontFamily: _regular);

  /// Phosphor "speakerSlash": video sound off.
  static const IconData soundOff = IconData(0xe45a, fontFamily: _regular);

  /// Phosphor "videoCamera".
  static const IconData video = IconData(0xe4da, fontFamily: _regular);

  /// Phosphor "crosshair": the centre of a pin-dropping map.
  static const IconData crosshair = IconData(0xe1d6, fontFamily: _regular);

  /// Phosphor "path": a route to follow.
  static const IconData route = IconData(0xe39c, fontFamily: _regular);

  /// Phosphor "bellSlash": a muted conversation.
  static const IconData alertsOff = IconData(0xe0d4, fontFamily: _regular);

  /// Phosphor "wifiSlash": no connection.
  static const IconData noConnection = IconData(0xe4f2, fontFamily: _regular);

  /// Phosphor "cloudSlash": waiting to upload.
  static const IconData cloudOff = IconData(0xe1b6, fontFamily: _regular);

  /// Phosphor "sun: the light theme".
  static const IconData sun = IconData(0xe472, fontFamily: _regular);

  /// Phosphor "moon: the dark theme".
  static const IconData moon = IconData(0xe330, fontFamily: _regular);

  /// Phosphor "circleHalf: follow the phone theme".
  static const IconData themeSystem = IconData(0xe18c, fontFamily: _regular);

  /// Phosphor "users: people who follow".
  static const IconData users = IconData(0xe4d6, fontFamily: _regular);

  /// Phosphor "hourglass: delayed sharing".
  static const IconData hourglass = IconData(0xe2b2, fontFamily: _regular);

  /// Phosphor "devices: your phones and tablets".
  static const IconData devices = IconData(0xeba4, fontFamily: _regular);

  /// Phosphor "cloudArrowUp: backup".
  static const IconData cloudUp = IconData(0xe1ae, fontFamily: _regular);

  /// Phosphor "key: your recovery key".
  static const IconData key = IconData(0xe2d6, fontFamily: _regular);

  /// Phosphor "mapPinArea: privacy zones".
  static const IconData pinArea = IconData(0xee3a, fontFamily: _regular);

  /// Phosphor "circleDashed": an area made for you (ADR 0032).
  static const IconData area = IconData(0xe602, fontFamily: _regular);

  /// Phosphor "ranking: the weekly list".
  static const IconData ranking = IconData(0xed62, fontFamily: _regular);

  /// Phosphor "gear: settings".
  static const IconData gear = IconData(0xe270, fontFamily: _regular);

  /// Phosphor "palette: colours".
  static const IconData palette = IconData(0xe6c8, fontFamily: _regular);

  /// Phosphor "database: your data".
  static const IconData database = IconData(0xe1de, fontFamily: _regular);

  /// Phosphor "eye: who can see".
  static const IconData eye = IconData(0xe220, fontFamily: _regular);

  /// Phosphor "lockSimple: private".
  static const IconData lockSimple = IconData(0xe308, fontFamily: _regular);

  /// Phosphor "bell: notifications".
  static const IconData bell = IconData(0xe0ce, fontFamily: _regular);

  /// The bold version of [icon] (the sport picker and sheets, where the icon carries the choice),
  /// or [icon] itself when it has none.
  static IconData bold(IconData icon) => WpSportIcons.owns(icon)
      ? WpSportIcons.bold(icon)
      : icon.fontFamily == _regular
      ? (_boldSet[icon.codePoint] ?? icon)
      : icon;

  static const Map<int, IconData> _boldSet = {
    0xe71c: IconData(0xe71c, fontFamily: _boldFamily),
    0xe71e: IconData(0xe71e, fontFamily: _boldFamily),
    0xe4e8: IconData(0xe4e8, fontFamily: _boldFamily),
    0xe716: IconData(0xe716, fontFamily: _boldFamily),
    0xe724: IconData(0xe724, fontFamily: _boldFamily),
    0xee02: IconData(0xee02, fontFamily: _boldFamily),
    0xe726: IconData(0xe726, fontFamily: _boldFamily),
    0xea3e: IconData(0xea3e, fontFamily: _boldFamily),
    0xea36: IconData(0xea36, fontFamily: _boldFamily),
    0xe492: IconData(0xe492, fontFamily: _boldFamily),
    0xe730: IconData(0xe730, fontFamily: _boldFamily),
    0xed60: IconData(0xed60, fontFamily: _boldFamily),
    0xe0d6: IconData(0xe0d6, fontFamily: _boldFamily),
    0xe73a: IconData(0xe73a, fontFamily: _boldFamily),
    0xea88: IconData(0xea88, fontFamily: _boldFamily),
    0xed54: IconData(0xed54, fontFamily: _boldFamily),
    0xecca: IconData(0xecca, fontFamily: _boldFamily),
    0xe736: IconData(0xe736, fontFamily: _boldFamily),
    0xecb6: IconData(0xecb6, fontFamily: _boldFamily),
    0xe0b6: IconData(0xe0b6, fontFamily: _boldFamily),
    0xed5c: IconData(0xed5c, fontFamily: _boldFamily),
    0xe6cc: IconData(0xe6cc, fontFamily: _boldFamily),
    0xe1fe: IconData(0xe1fe, fontFamily: _boldFamily),
    0xe154: IconData(0xe154, fontFamily: _boldFamily),
  };

  /// The filled version of [icon] (a selected tab, a given cheer), or [icon] itself when it has
  /// none.
  static IconData filled(IconData icon) => WpSportIcons.owns(icon)
      // Sport pictograms are solid already: the bold weight marks the chosen one.
      ? WpSportIcons.bold(icon)
      : icon.fontFamily == _regular
      ? (_filled[icon.codePoint] ?? icon)
      : icon;

  static const Map<int, IconData> _filled = {
    0xe44a: IconData(0xe44a, fontFamily: _fill),
    0xe45a: IconData(0xe45a, fontFamily: _fill),
    0xe4da: IconData(0xe4da, fontFamily: _fill),
    0xe4c4: IconData(0xe4c4, fontFamily: _fill),
    0xe712: IconData(0xe712, fontFamily: _fill),
    0xe40c: IconData(0xe40c, fontFamily: _fill),
    0xe7b4: IconData(0xe7b4, fontFamily: _fill),
    0xea38: IconData(0xea38, fontFamily: _fill),
    0xe242: IconData(0xe242, fontFamily: _fill),
    0xed60: IconData(0xed60, fontFamily: _fill),
    0xea88: IconData(0xea88, fontFamily: _fill),
    0xecca: IconData(0xecca, fontFamily: _fill),
    0xecb6: IconData(0xecb6, fontFamily: _fill),
    0xe6cc: IconData(0xe6cc, fontFamily: _fill),
    0xe000: IconData(0xe000, fontFamily: _fill),
    0xe3d4: IconData(0xe3d4, fontFamily: _fill),
    0xe0ce: IconData(0xe0ce, fontFamily: _fill),
    0xe058: IconData(0xe058, fontFamily: _fill),
    0xe138: IconData(0xe138, fontFamily: _fill),
    0xe150: IconData(0xe150, fontFamily: _fill),
    0xe0c8: IconData(0xe0c8, fontFamily: _fill),
    0xe0da: IconData(0xe0da, fontFamily: _fill),
    0xe0de: IconData(0xe0de, fontFamily: _fill),
    0xe10a: IconData(0xe10a, fontFamily: _fill),
    0xe154: IconData(0xe154, fontFamily: _fill),
    0xe182: IconData(0xe182, fontFamily: _fill),
    0xe6a0: IconData(0xe6a0, fontFamily: _fill),
    0xe13a: IconData(0xe13a, fontFamily: _fill),
    0xe7ae: IconData(0xe7ae, fontFamily: _fill),
    0xe4f6: IconData(0xe4f6, fontFamily: _fill),
    0xe68e: IconData(0xe68e, fontFamily: _fill),
    0xe168: IconData(0xe168, fontFamily: _fill),
    0xe1ca: IconData(0xe1ca, fontFamily: _fill),
    0xe4a6: IconData(0xe4a6, fontFamily: _fill),
    0xe39c: IconData(0xe39c, fontFamily: _fill),
    0xe184: IconData(0xe184, fontFamily: _fill),
    0xe18a: IconData(0xe18a, fontFamily: _fill),
    0xe3b4: IconData(0xe3b4, fontFamily: _fill),
    0xe4e2: IconData(0xe4e2, fontFamily: _fill),
    0xe136: IconData(0xe136, fontFamily: _fill),
    0xe2c2: IconData(0xe2c2, fontFamily: _fill),
    0xe23a: IconData(0xe23a, fontFamily: _fill),
    0xe434: IconData(0xe434, fontFamily: _fill),
    0xe6fc: IconData(0xe6fc, fontFamily: _fill),
    0xe244: IconData(0xe244, fontFamily: _fill),
    0xe2a8: IconData(0xe2a8, fontFamily: _fill),
    0xe2ac: IconData(0xe2ac, fontFamily: _fill),
    0xed54: IconData(0xed54, fontFamily: _fill),
    0xe2ce: IconData(0xe2ce, fontFamily: _fill),
    0xe466: IconData(0xe466, fontFamily: _fill),
    0xe308: IconData(0xe308, fontFamily: _fill),
    0xe0e6: IconData(0xe0e6, fontFamily: _fill),
    0xe31a: IconData(0xe31a, fontFamily: _fill),
    0xe320: IconData(0xe320, fontFamily: _fill),
    0xe208: IconData(0xe208, fontFamily: _fill),
    0xe1fe: IconData(0xe1fe, fontFamily: _fill),
    0xedd6: IconData(0xedd6, fontFamily: _fill),
    0xe1b6: IconData(0xe1b6, fontFamily: _fill),
    0xe628: IconData(0xe628, fontFamily: _fill),
    0xe39e: IconData(0xe39e, fontFamily: _fill),
    0xe3a0: IconData(0xe3a0, fontFamily: _fill),
    0xe4c2: IconData(0xe4c2, fontFamily: _fill),
    0xe4ce: IconData(0xe4ce, fontFamily: _fill),
    0xe2ca: IconData(0xe2ca, fontFamily: _fill),
    0xe3e2: IconData(0xe3e2, fontFamily: _fill),
    0xe316: IconData(0xe316, fontFamily: _fill),
    0xe3d0: IconData(0xe3d0, fontFamily: _fill),
    0xe28c: IconData(0xe28c, fontFamily: _fill),
    0xe3e6: IconData(0xe3e6, fontFamily: _fill),
    0xe3ee: IconData(0xe3ee, fontFamily: _fill),
    0xe038: IconData(0xe038, fontFamily: _fill),
    0xe0d6: IconData(0xe0d6, fontFamily: _fill),
    0xe730: IconData(0xe730, fontFamily: _fill),
    0xe0ea: IconData(0xe0ea, fontFamily: _fill),
    0xebb6: IconData(0xebb6, fontFamily: _fill),
    0xe30c: IconData(0xe30c, fontFamily: _fill),
    0xe398: IconData(0xe398, fontFamily: _fill),
    0xe53a: IconData(0xe53a, fontFamily: _fill),
    0xe408: IconData(0xe408, fontFamily: _fill),
    0xe412: IconData(0xe412, fontFamily: _fill),
    0xe46c: IconData(0xe46c, fontFamily: _fill),
    0xe736: IconData(0xe736, fontFamily: _fill),
    0xe19a: IconData(0xe19a, fontFamily: _fill),
    0xe492: IconData(0xe492, fontFamily: _fill),
    0xe67e: IconData(0xe67e, fontFamily: _fill),
    0xe2e4: IconData(0xe2e4, fontFamily: _fill),
    0xe4c0: IconData(0xe4c0, fontFamily: _fill),
    0xe73a: IconData(0xe73a, fontFamily: _fill),
    0xe4e0: IconData(0xe4e0, fontFamily: _fill),
    0xe0b6: IconData(0xe0b6, fontFamily: _fill),
    0xed5c: IconData(0xed5c, fontFamily: _fill),
  };
}
