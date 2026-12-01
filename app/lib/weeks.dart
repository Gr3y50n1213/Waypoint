/// When a week starts, for every week in the app: the Log, Progress, the streak, the week cards
/// and club boards (ADR 0014, decision 41). The phone's region decides (Sunday in the US, Monday
/// in most of Europe, Saturday in much of the Middle East) unless it is changed in Settings.
///
/// One value for the whole app, set at start and whenever the setting changes (main.dart), so
/// "this week" means the same everywhere. Monday until then, which is also what tests see.
class Weeks {
  Weeks._();

  /// The first day of the week, as [DateTime.weekday] (1 Monday to 7 Sunday).
  static int firstDay = DateTime.monday;

  /// Midnight on the first day of the week that holds [d].
  static DateTime start(DateTime d) =>
      DateTime(d.year, d.month, d.day - indexOf(d));

  /// Where [d] falls in its week: 0 for the first day, 6 for the last.
  static int indexOf(DateTime d) => (d.weekday - firstDay + 7) % 7;

  /// The [DateTime.weekday] of the day at [index] in the week.
  static int weekdayAt(int index) => (firstDay - 1 + index) % 7 + 1;

  /// Days after [d] still in its week.
  static int daysLeft(DateTime d) => 6 - indexOf(d);

  static const _letters = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];

  /// One letter per day, in the week's order (for day bars).
  static List<String> get letters => [
    for (var i = 0; i < 7; i++) _letters[weekdayAt(i) - 1],
  ];

  static const _names = [
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday',
    'Sunday',
  ];

  /// The name of a [DateTime.weekday].
  static String nameOf(int weekday) => _names[weekday - 1];

  // Unicode CLDR week data (supplemental weekData, "firstDay"): regions whose week starts on
  // Sunday, Saturday or Friday. Every other region starts on Monday.
  static const _sunday = {
    'AG', 'AS', 'BD', 'BR', 'BS', 'BT', 'BW', 'BZ', 'CA', 'CN', 'CO', 'DM', //
    'DO', 'ET', 'GT', 'GU', 'HK', 'HN', 'ID', 'IL', 'IN', 'JM', 'JP', 'KE', //
    'KH', 'KR', 'LA', 'MH', 'MM', 'MO', 'MT', 'MX', 'MZ', 'NI', 'NP', 'PA', //
    'PE', 'PH', 'PK', 'PR', 'PT', 'PY', 'SA', 'SG', 'SV', 'TH', 'TT', 'TW', //
    'UM', 'US', 'VE', 'VI', 'WS', 'YE', 'ZA', 'ZW',
  };
  static const _saturday = {
    'AE', 'AF', 'BH', 'DJ', 'DZ', 'EG', 'IQ', 'IR', 'JO', 'KW', 'LY', 'OM', //
    'QA', 'SD', 'SY',
  };

  /// The first day of the week in the region [country] (a two-letter code, as the phone gives
  /// it); Monday when it is unknown.
  static int ofRegion(String? country) {
    final c = country?.toUpperCase();
    if (c == null) return DateTime.monday;
    if (_sunday.contains(c)) return DateTime.sunday;
    if (_saturday.contains(c)) return DateTime.saturday;
    if (c == 'MV') return DateTime.friday;
    return DateTime.monday;
  }
}
