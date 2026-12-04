part of 'social_service.dart';

// Clubs, events, challenges and segments (wireframes docs/design/wireframes/clubs-screens.html;
// server: server/src/clubs.rs and server/src/segments.rs). A private club's posts and events are
// locked with the club's key, which admins hand to members in envelopes; nothing about a
// challenge or a segment time leaves the phone except the total or the time, signed.

enum JoinPolicy {
  open('Open', 'Anyone can join at once'),
  request('Ask to join', 'An admin approves each person'),
  invite('Invite only', 'Only people an admin invites');

  const JoinPolicy(this.label, this.line);
  final String label;
  final String line;

  static JoinPolicy of(String s) => switch (s) {
    'open' => JoinPolicy.open,
    'invite' => JoinPolicy.invite,
    _ => JoinPolicy.request,
  };
}

enum ClubRole {
  owner('Owner'),
  admin('Admin'),
  member('Member');

  const ClubRole(this.label);
  final String label;

  static ClubRole of(String? s) => switch (s) {
    'owner' => ClubRole.owner,
    'admin' => ClubRole.admin,
    _ => ClubRole.member,
  };
}

/// Your place in a club.
enum ClubStatus { none, requested, invited, active }

class Club {
  const Club({
    required this.id,
    required this.name,
    required this.description,
    required this.isPublic,
    required this.policy,
    required this.members,
    this.role,
    this.status = ClubStatus.none,
    this.infoSealed,
    this.infoEpoch = 0,
    this.nameLocked = false,
  });

  /// A private club's name and description, sealed with the club key (security audit H2); the
  /// server keeps no readable name for a private club.
  final String? infoSealed;
  final int infoEpoch;

  /// The details could not be opened on this phone yet (its club key has not arrived); [name]
  /// then says only "Private club".
  final bool nameLocked;

  final String id;
  final String name;
  final String description;
  final bool isPublic;
  final JoinPolicy policy;
  final int members;
  final ClubRole? role;
  final ClubStatus status;

  bool get isMember => status == ClubStatus.active;
  bool get isAdmin => isMember && role != null && role != ClubRole.member;
  bool get isOwner => isMember && role == ClubRole.owner;

  /// A private club's posts and events are locked with the club key; a public club's are not.
  bool get locked => !isPublic;

  /// Two letters for the club's badge.
  String get initials {
    final words = name
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .toList();
    if (words.isEmpty) return '?';
    if (words.length == 1) {
      return words.first.substring(0, min(2, words.first.length)).toUpperCase();
    }
    return (words[0][0] + words[1][0]).toUpperCase();
  }

  Club withStatus(ClubStatus s, {ClubRole? role, int? members}) => Club(
    id: id,
    name: name,
    description: description,
    isPublic: isPublic,
    policy: policy,
    members: members ?? this.members,
    role: role ?? this.role,
    status: s,
    infoSealed: infoSealed,
    infoEpoch: infoEpoch,
    nameLocked: nameLocked,
  );

  /// The same club with its details opened on this phone, or marked as not openable yet.
  Club withInfo(String name, String description, {bool locked = false}) => Club(
    id: id,
    name: name,
    description: description,
    isPublic: isPublic,
    policy: policy,
    members: members,
    role: role,
    status: status,
    infoSealed: infoSealed,
    infoEpoch: infoEpoch,
    nameLocked: locked,
  );

  static Club fromJson(Map<String, dynamic> j) => Club(
    id: j['id'] as String,
    name: safeText(j['name'] as String? ?? 'Club', max: 60),
    description: j['description'] as String? ?? '',
    isPublic: j['public'] == true,
    policy: JoinPolicy.of(j['join_policy'] as String? ?? ''),
    members: (j['members'] as num?)?.toInt() ?? 0,
    role: j['role'] == null ? null : ClubRole.of(j['role'] as String?),
    status: switch (j['status']) {
      'active' => ClubStatus.active,
      'requested' => ClubStatus.requested,
      'invited' => ClubStatus.invited,
      _ => ClubStatus.none,
    },
    infoSealed: j['info_sealed'] as String?,
    infoEpoch: (j['info_epoch'] as num?)?.toInt() ?? 0,
  );
}

class ClubMember {
  const ClubMember({
    required this.username,
    required this.displayName,
    required this.role,
    required this.sinceMs,
  });
  final String username;
  final String displayName;
  final ClubRole role;
  final int sinceMs;
  String get shownName => displayName.isEmpty ? username : displayName;
}

enum Rsvp {
  going('Going'),
  maybe('Maybe'),
  no('No');

  const Rsvp(this.label);
  final String label;

  static Rsvp? of(String? s) => switch (s) {
    'going' => Rsvp.going,
    'maybe' => Rsvp.maybe,
    'no' => Rsvp.no,
    _ => null,
  };
}

class ClubEvent {
  const ClubEvent({
    required this.id,
    required this.clubId,
    required this.owner,
    required this.startsMs,
    required this.endsMs,
    required this.going,
    required this.mine,
    this.rsvp,
    this.title,
    this.place = '',
    this.details = '',
    this.pin,
  });

  final String id;
  final String? clubId;

  /// The meeting point dropped on the map (inside the locked body for a locked club).
  final (double, double)? pin;
  final String owner;
  final int startsMs;
  final int endsMs;
  final int going;
  final Rsvp? rsvp;

  /// Null when the event could not be opened (its key has not reached this phone).
  final String? title;
  final String place;
  final String details;

  /// You organised it.
  final bool mine;

  bool get locked => title == null;

  /// The same event with the going count from a fresh list of who answered.
  ClubEvent withGoing(int n) => ClubEvent(
    id: id,
    clubId: clubId,
    owner: owner,
    startsMs: startsMs,
    endsMs: endsMs,
    going: n,
    mine: mine,
    rsvp: rsvp,
    title: title,
    place: place,
    details: details,
    pin: pin,
  );

  ClubEvent withRsvp(Rsvp r) => ClubEvent(
    id: id,
    clubId: clubId,
    owner: owner,
    startsMs: startsMs,
    endsMs: endsMs,
    going:
        going +
        (r == Rsvp.going && rsvp != Rsvp.going ? 1 : 0) -
        (r != Rsvp.going && rsvp == Rsvp.going ? 1 : 0),
    mine: mine,
    rsvp: r,
    title: title,
    place: place,
    details: details,
    pin: pin,
  );
}

class EventPeople {
  const EventPeople(this.going, this.maybe);
  final List<String> going;
  final List<String> maybe;
}

enum ChallengeKind {
  distance('Distance'),
  time('Time'),
  climb('Climb'),
  count('Days');

  const ChallengeKind(this.label);
  final String label;

  String get wire => this == ChallengeKind.count ? 'count' : name;

  static ChallengeKind of(String s) => switch (s) {
    'time' => ChallengeKind.time,
    'climb' => ChallengeKind.climb,
    'count' => ChallengeKind.count,
    _ => ChallengeKind.distance,
  };
}

class Challenge {
  const Challenge({
    required this.id,
    required this.title,
    required this.kind,
    required this.sport,
    required this.target,
    required this.startsMs,
    required this.endsMs,
    required this.entrants,
    required this.joined,
    this.clubId,
    this.value,
    this.titleSealed,
    this.titleEpoch = 0,
  });

  final String id;
  final String title;
  final ChallengeKind kind;

  /// A private club's challenge title, sealed with the club key (security audit M6).
  final String? titleSealed;
  final int titleEpoch;

  /// Empty for any sport.
  final String sport;

  /// Metres (distance, climb), seconds (time) or active days (count).
  final int target;
  final int startsMs;
  final int endsMs;
  final int entrants;
  final bool joined;
  final String? clubId;

  /// Your progress, counted on this phone; null when not counted yet.
  final int? value;

  double get progress =>
      value == null ? 0 : (value! / target).clamp(0, 1).toDouble();
  bool get done => value != null && value! >= target;
  bool started(int now) => now >= startsMs;
  bool ended(int now) => now > endsMs;

  Challenge copyWith({
    bool? joined,
    int? value,
    int? entrants,
    String? title,
  }) => Challenge(
    id: id,
    title: title ?? this.title,
    kind: kind,
    sport: sport,
    target: target,
    startsMs: startsMs,
    endsMs: endsMs,
    entrants: entrants ?? this.entrants,
    joined: joined ?? this.joined,
    clubId: clubId,
    value: value ?? this.value,
    titleSealed: titleSealed,
    titleEpoch: titleEpoch,
  );

  static Challenge fromJson(Map<String, dynamic> j) => Challenge(
    id: j['id'] as String,
    title: safeText(j['title'] as String? ?? 'Challenge', max: 80),
    kind: ChallengeKind.of(j['kind'] as String? ?? ''),
    sport: j['sport'] as String? ?? '',
    target: (j['target'] as num?)?.toInt() ?? 1,
    startsMs: (j['starts_ms'] as num?)?.toInt() ?? 0,
    endsMs: (j['ends_ms'] as num?)?.toInt() ?? 0,
    entrants: (j['entrants'] as num?)?.toInt() ?? 0,
    joined: j['joined'] == true,
    clubId: j['club_id'] as String?,
    titleSealed: j['title_sealed'] as String?,
    titleEpoch: (j['title_epoch'] as num?)?.toInt() ?? 0,
  );
}

class Standing {
  const Standing({
    required this.rank,
    required this.name,
    required this.value,
    required this.done,
    required this.mine,
  });
  final int rank;
  final String name;
  final int value;
  final bool done;
  final bool mine;
}

class Segment {
  const Segment({
    required this.id,
    required this.name,
    required this.sport,
    required this.points,
    required this.distanceM,
    this.createdBy,
  });
  final String id;
  final String name;
  final String sport;
  final List<(double, double)> points;
  final double distanceM;
  final String? createdBy;

  static Segment fromJson(Map<String, dynamic> j) => Segment(
    id: j['id'] as String,
    name: safeText(j['name'] as String? ?? 'Segment', max: 80),
    sport: j['sport'] as String? ?? 'run',
    distanceM: (j['distance_m'] as num?)?.toDouble() ?? 0,
    createdBy: j['created_by'] as String?,
    points: [
      for (final p in (j['points'] as List? ?? const []))
        if (p is List && p.length == 2)
          ((p[0] as num).toDouble(), (p[1] as num).toDouble()),
    ],
  );
}

class SegmentRow {
  const SegmentRow({
    required this.rank,
    required this.effortId,
    required this.name,
    required this.elapsedMs,
    required this.day,
    required this.mine,
  });
  final int rank;
  final String effortId;
  final String name;
  final int elapsedMs;
  final String day;
  final bool mine;
}

/// A segment found on one of your activities, with your time on it.
class SegmentEffort {
  const SegmentEffort({
    required this.segment,
    required this.activityId,
    required this.elapsedMs,
    required this.day,
    this.publishedId,
  });
  final Segment segment;
  final String activityId;
  final int elapsedMs;

  /// YYYY-MM-DD, the only date published.
  final String day;

  /// The effort's id on the server once you published it.
  final String? publishedId;
  bool get published => publishedId != null;

  SegmentEffort withPublished(String? id) => SegmentEffort(
    segment: segment,
    activityId: activityId,
    elapsedMs: elapsedMs,
    day: day,
    publishedId: id,
  );
}

/// One person's totals on a club leaderboard, from the activities they shared with the club.
class BoardRow {
  const BoardRow(this.owner, this.distanceM, this.movingS, this.climbM);
  final String owner;
  final double distanceM;
  final double movingS;
  final double climbM;
}

enum BoardMeasure { distance, time, climb }

/// How far back a leaderboard counts.
enum BoardPeriod {
  week('This week'),
  month('Month'),
  year('Year');

  const BoardPeriod(this.label);
  final String label;

  /// The start of the period containing [now], in local time.
  DateTime start(DateTime now) => switch (this) {
    BoardPeriod.week => Weeks.start(now),
    BoardPeriod.month => DateTime(now.year, now.month),
    BoardPeriod.year => DateTime(now.year),
  };
}

// ---- pure logic, tested on its own ----

/// Totals per person from club posts that started in the period, biggest first by [by].
List<BoardRow> clubBoard(
  List<FeedPost> posts,
  DateTime from, {
  BoardMeasure by = BoardMeasure.distance,
}) {
  final fromMs = from.millisecondsSinceEpoch;
  final sums = <String, (double, double, double)>{};
  for (final p in posts) {
    final a = p.activity;
    if (a == null || a.startMs < fromMs) continue;
    final s = sums[p.owner] ?? (0, 0, 0);
    sums[p.owner] = (s.$1 + a.distanceM, s.$2 + a.movingS, s.$3 + a.ascentM);
  }
  final rows = [
    for (final e in sums.entries)
      BoardRow(e.key, e.value.$1, e.value.$2, e.value.$3),
  ];
  double v(BoardRow r) => switch (by) {
    BoardMeasure.distance => r.distanceM,
    BoardMeasure.time => r.movingS,
    BoardMeasure.climb => r.climbM,
  };
  rows.sort((a, b) => v(b).compareTo(v(a)));
  return rows;
}

/// Your progress on [c] from your own activities: metres, seconds, metres up, or the number of
/// different days with an activity, counting only the challenge's dates and sport.
int challengeProgress(Challenge c, List<ActivitySummary> activities) {
  var total = 0.0;
  final days = <String>{};
  for (final a in activities) {
    if (a.startMs < c.startsMs || a.startMs > c.endsMs) continue;
    if (c.sport.isNotEmpty && a.sport != c.sport) continue;
    switch (c.kind) {
      case ChallengeKind.distance:
        total += a.distanceM;
      case ChallengeKind.time:
        total += a.movingS;
      case ChallengeKind.climb:
        total += a.elevationGainM;
      case ChallengeKind.count:
        final d = DateTime.fromMillisecondsSinceEpoch(a.startMs);
        days.add('${d.year}-${d.month}-${d.day}');
    }
  }
  return c.kind == ChallengeKind.count ? days.length : total.round();
}

double _metres((double, double) a, (double, double) b) {
  const r = 6371000.0;
  final la1 = a.$1 * pi / 180, la2 = b.$1 * pi / 180;
  final dla = la2 - la1, dlo = (b.$2 - a.$2) * pi / 180;
  final h = pow(sin(dla / 2), 2) + cos(la1) * cos(la2) * pow(sin(dlo / 2), 2);
  return 2 * r * asin(sqrt(h.toDouble()));
}

/// How long the activity took over [segment], in milliseconds, or null when it did not ride or
/// run the whole segment in order. The track must pass within [near] metres (or the track's
/// own point spacing, if wider) of the segment's start, end and points between.
///
/// The time at a track point comes from its place in the recording: the track and the time
/// samples are both spread evenly over the same recorded points, so the n-th of 600 track
/// points is as far through the recording as the matching time sample. (Working from distance
/// along the track instead let one GPS jump, such as a first fix far away, skew every time.)
int? matchSegment(
  List<(double, double)> segment,
  List<(double, double)> track,
  List<double> elapsedS, {
  double near = 30,
}) {
  if (segment.length < 2 || track.length < 2 || elapsedS.length < 2) {
    return null;
  }
  double timeAt(int i) {
    final f = i / (track.length - 1) * (elapsedS.length - 1);
    final a = f.floor().clamp(0, elapsedS.length - 1);
    final b = min(a + 1, elapsedS.length - 1);
    return elapsedS[a] + (f - a) * (elapsedS[b] - elapsedS[a]);
  }

  // Thinned tracks of long activities have points tens of metres apart: allow for that.
  final gaps = [
    for (var i = 1; i < track.length; i++) _metres(track[i - 1], track[i]),
  ]..sort();
  near = max(near, gaps[gaps.length ~/ 2]);

  // Checkpoints along the segment: its ends and enough points between to follow its shape.
  final step = max(1, segment.length ~/ 20);
  final checks = [
    for (var i = 0; i < segment.length; i += step) segment[i],
    if ((segment.length - 1) % step != 0) segment.last,
  ];
  int? best;
  for (var s = 0; s < track.length; s++) {
    if (_metres(track[s], checks.first) > near) continue;
    // Start from the closest point to the segment's start in this pass, never a later one
    // (that would cut the time short).
    final here = _metres(track[s], checks.first);
    if ((s + 1 < track.length && _metres(track[s + 1], checks.first) < here) ||
        (s > 0 && _metres(track[s - 1], checks.first) <= here)) {
      continue;
    }
    var k = 1;
    var i = s;
    while (i < track.length && k < checks.length) {
      if (_metres(track[i], checks[k]) <= near) {
        // Move on to the closest point to this checkpoint.
        while (i + 1 < track.length &&
            _metres(track[i + 1], checks[k]) < _metres(track[i], checks[k])) {
          i++;
        }
        k++;
      } else {
        i++;
      }
    }
    if (k < checks.length) continue;
    final ms = ((timeAt(i) - timeAt(s)) * 1000).round();
    if (ms > 0 && (best == null || ms < best)) best = ms;
  }
  return best;
}

// ---- the service ----

abstract class ClubService extends ChangeNotifier {
  bool get available;

  /// Called when a challenge you joined is seen completed for the first time (for its medal).
  VoidCallback? onChallengeDone;

  /// Where completed challenges are noted on this phone, id to the time first seen done
  /// (MedalsService reads it; challenges leave the server's list once they end).
  static const doneChallengesPref = 'medals.challenges';

  /// Segments inside a map box (min lat, min lon, max lat, max lon, up to 2 degrees across).
  Future<List<Segment>> segmentsIn(
    (double, double, double, double) box,
  ) async => const [];

  /// Public routes inside a map box, without their lines (ADR 0008).
  Future<List<PublicRouteListing>> publicRoutesIn(
    (double, double, double, double) box,
  ) async => const [];

  /// One public route with its line.
  Future<PublicRoute> publicRoute(String id) async =>
      throw const SocialException('Public routes need an account.');

  /// Shares a route with everyone signed in. [points] must already be trimmed (see
  /// trimForPublic); [id] is a new item id, kept on this phone to stop sharing later.
  Future<void> publishRoute(
    String id,
    String name,
    String sport,
    List<(double, double)> points,
  ) async => throw const SocialException('Public routes need an account.');

  /// Stops sharing a route.
  Future<void> withdrawRoute(String id) async =>
      throw const SocialException('Public routes need an account.');

  Future<List<Club>> myClubs();
  Future<List<Club>> searchClubs(String query);
  Future<Club> club(String id);
  Future<Club> createClub({
    required String name,
    required String description,
    required bool isPublic,
    required JoinPolicy policy,
  });
  Future<void> editClub(
    Club club, {
    required String name,
    required String description,
    required JoinPolicy policy,
  });
  Future<void> deleteClub(Club club);
  Future<Club> join(Club club);
  Future<void> leave(Club club);
  Future<List<ClubMember>> members(Club club, {ClubStatus status});

  /// approve, decline, invite, remove, make_admin, make_member, make_owner.
  Future<void> memberAction(Club club, String username, String action);

  Future<List<FeedPost>> clubPosts(Club club, {int? before});
  Future<void> shareToClub(Club club, LogItem item);
  Future<List<BoardRow>> board(Club club, BoardPeriod period, BoardMeasure by);

  Future<List<ClubEvent>> events(Club club);
  Future<List<ClubEvent>> upcoming();
  Future<ClubEvent> saveEvent(
    Club club, {
    String? id,
    required String title,
    required String place,
    required String details,
    required DateTime starts,
    required DateTime ends,
    (double, double)? pin,
  });
  Future<void> deleteEvent(ClubEvent event);
  Future<ClubEvent> rsvp(ClubEvent event, Rsvp answer);
  Future<EventPeople> people(ClubEvent event);

  Future<List<Challenge>> challenges();
  Future<Challenge> createChallenge({
    required String title,
    required ChallengeKind kind,
    required String sport,
    required int target,
    required DateTime starts,
    required DateTime ends,
    String? clubId,
  });
  Future<Challenge> joinChallenge(Challenge c);
  Future<void> leaveChallenge(Challenge c);
  Future<List<Standing>> standings(Challenge c);

  Future<List<SegmentEffort>> segmentsOn(String activityId);
  Future<SegmentEffort> publishEffort(SegmentEffort e);
  Future<SegmentEffort> withdrawEffort(SegmentEffort e);
  Future<List<SegmentRow>> leaderboard(Segment s, String period);
  Future<Segment> createSegment({
    required String name,
    required String sport,
    required List<(double, double)> points,
  });
}

class NoClubService extends ClubService {
  @override
  bool get available => false;
  Never _no() => throw const SocialException('Sign in to use clubs.');
  @override
  Future<List<Club>> myClubs() async => const [];
  @override
  Future<List<Club>> searchClubs(String query) async => const [];
  @override
  Future<Club> club(String id) => _no();
  @override
  Future<Club> createClub({
    required String name,
    required String description,
    required bool isPublic,
    required JoinPolicy policy,
  }) => _no();
  @override
  Future<void> editClub(
    Club club, {
    required String name,
    required String description,
    required JoinPolicy policy,
  }) => _no();
  @override
  Future<void> deleteClub(Club club) => _no();
  @override
  Future<Club> join(Club club) => _no();
  @override
  Future<void> leave(Club club) => _no();
  @override
  Future<List<ClubMember>> members(
    Club club, {
    ClubStatus status = ClubStatus.active,
  }) async => const [];
  @override
  Future<void> memberAction(Club club, String username, String action) => _no();
  @override
  Future<List<FeedPost>> clubPosts(Club club, {int? before}) async => const [];
  @override
  Future<void> shareToClub(Club club, LogItem item) => _no();
  @override
  Future<List<BoardRow>> board(
    Club club,
    BoardPeriod period,
    BoardMeasure by,
  ) async => const [];
  @override
  Future<List<ClubEvent>> events(Club club) async => const [];
  @override
  Future<List<ClubEvent>> upcoming() async => const [];
  @override
  Future<ClubEvent> saveEvent(
    Club club, {
    String? id,
    required String title,
    required String place,
    required String details,
    required DateTime starts,
    required DateTime ends,
    (double, double)? pin,
  }) => _no();
  @override
  Future<void> deleteEvent(ClubEvent event) => _no();
  @override
  Future<ClubEvent> rsvp(ClubEvent event, Rsvp answer) => _no();
  @override
  Future<EventPeople> people(ClubEvent event) async =>
      const EventPeople([], []);
  @override
  Future<List<Challenge>> challenges() async => const [];
  @override
  Future<Challenge> createChallenge({
    required String title,
    required ChallengeKind kind,
    required String sport,
    required int target,
    required DateTime starts,
    required DateTime ends,
    String? clubId,
  }) => _no();
  @override
  Future<Challenge> joinChallenge(Challenge c) => _no();
  @override
  Future<void> leaveChallenge(Challenge c) => _no();
  @override
  Future<List<Standing>> standings(Challenge c) async => const [];
  @override
  Future<List<SegmentEffort>> segmentsOn(String activityId) async => const [];
  @override
  Future<SegmentEffort> publishEffort(SegmentEffort e) => _no();
  @override
  Future<SegmentEffort> withdrawEffort(SegmentEffort e) => _no();
  @override
  Future<List<SegmentRow>> leaderboard(Segment s, String period) async =>
      const [];
  @override
  Future<Segment> createSegment({
    required String name,
    required String sport,
    required List<(double, double)> points,
  }) => _no();
}

class ServerClubService extends ClubService {
  ServerClubService(this._social) {
    _social.addListener(notifyListeners);
  }

  final ServerSocialService _social;

  @override
  bool get available => _social.available;

  AccountSession get _s => _social._s;
  Backend get _backend => _social._backend;

  Future<ServerReply> _call(
    String method,
    String path, {
    Map<String, Object?>? body,
  }) => _social._call(method, path, body: body);

  Future<Map<String, dynamic>> _ok(String method, String path, String what) =>
      _social._ok(method, path, what);

  Future<Map<String, dynamic>> _step(
    String method,
    Map<String, Object?> args,
  ) => _social._step(method, args);

  SocialException _failed(ServerReply r, String what) =>
      _social._failed(r, what);

  Future<ServerReply> _versionedWrite(
    String method,
    String path,
    Map<String, Object?> body,
    Map<String, Object?> item, {
    required String kind,
    required String id,
    String parent = '',
  }) => _social._versionedWrite(
    method,
    path,
    body,
    item,
    kind: kind,
    id: id,
    parent: parent,
  );

  Future<ServerReply> _versionedDelete(
    String path, {
    required String kind,
    required String id,
    String parent = '',
  }) => _social._versionedDelete(path, kind: kind, id: id, parent: parent);

  /// Your signature on something you create for others to copy or follow (plan-d2.md, D2.2), or
  /// null when it cannot be made now: the server still takes it then, as made before signatures.
  /// A name or title as the server keeps it (the core's rule), so it is signed as kept:
  /// emoji joiners, tabs, edge spaces and anything past 80 characters go before signing.
  Future<String> _kept(String text) async {
    try {
      return (await _step('account_clean_text', {'text': text}))['text'] as String? ?? text.trim();
    } on SocialException {
      return text.trim();
    }
  }

  Future<String?> _ownerSig(Map<String, Object?> args) async {
    try {
      return (await _step('account_sign', args))['signature'] as String?;
    } on SocialException catch (e) {
      AppLog.add('owner signature', e);
      return null;
    }
  }

  /// The name you show on leaderboards and standings.
  String get _myName {
    final mine = _social._profile.mine;
    return mine == null ? _s.username : mine.shownName;
  }

  String _prefKey(String kind, String rest) =>
      '$kind:${_social._server}:${_s.accountId}:$rest';

  // ---- segments on the map and public routes ----

  /// The only way a box reaches the server: never its exact edges (MapStore.coarseBox).
  String _boxText((double, double, double, double) exact) {
    final b = MapStore.coarseBox(exact);
    return [b.$1, b.$2, b.$3, b.$4].map((v) => v.toStringAsFixed(5)).join(',');
  }

  @override
  Future<List<Segment>> segmentsIn((double, double, double, double) box) async {
    final b = await _ok('GET', '/v1/segments?bbox=${_boxText(box)}', 'segment');
    return [
      for (final s
          in (b['segments'] as List? ?? const []).cast<Map<String, dynamic>>())
        Segment.fromJson(s),
    ];
  }

  @override
  Future<List<PublicRouteListing>> publicRoutesIn(
    (double, double, double, double) box,
  ) async {
    final b = await _ok('GET', '/v1/routes?bbox=${_boxText(box)}', 'route');
    return [
      for (final r
          in (b['routes'] as List? ?? const []).cast<Map<String, dynamic>>())
        PublicRouteListing.fromJson(r),
    ];
  }

  @override
  Future<PublicRoute> publicRoute(String id) async {
    final b = await _ok('GET', '/v1/routes/$id', 'route');
    final pts = decodePublicBody(b['body'] as String?);
    if (pts == null) {
      throw const SocialException(
        'This route was shared in a form this version of Waypoint cannot read.',
      );
    }
    return PublicRoute(PublicRouteListing.fromJson(b), pts);
  }

  @override
  Future<void> publishRoute(
    String id,
    String name,
    String sport,
    List<(double, double)> points,
  ) async {
    name = await _kept(name);
    final file = encodePublicBody(points);
    final line = [
      for (final p in points) [p.$1, p.$2],
    ];
    final fields = {
      'kind': 'route',
      'id': id,
      'name': name,
      'sport': sport,
      'body': file,
      'points': line,
    };
    final sig = await _ownerSig(fields);
    final r = await _versionedWrite(
      'PUT',
      '/v1/routes/$id',
      {
        'name': name,
        'sport': sport,
        'body': file,
        'points': line,
        'signature': ?sig,
      },
      fields,
      kind: 'route',
      id: id,
    );
    if (r.status != 204 && r.status != 200) throw _failed(r, 'route');
  }

  @override
  Future<void> withdrawRoute(String id) async {
    final r = await _versionedDelete('/v1/routes/$id', kind: 'route', id: id);
    // Already gone counts as done: the aim is that it is not shared.
    if (r.status != 204 && r.status != 200 && r.status != 404) {
      throw _failed(r, 'route');
    }
  }

  // ---- clubs ----

  Future<List<Club>> _clubs(Map<String, dynamic> b) async => [
    for (final c
        in (b['clubs'] as List? ?? const []).cast<Map<String, dynamic>>())
      await _read(Club.fromJson(c)),
  ];

  /// What a private club's sealed details are bound to (with the club and the key epoch).
  static const _infoItem = 'info';

  /// Opens a private club's name and description with the club key. Without the key yet the club
  /// shows as "Private club". A readable name an older app left on the server is sealed by an
  /// admin's phone the first time it sees it (security audit H2).
  Future<Club> _read(Club c) async {
    if (c.isPublic) return c;
    final sealed = c.infoSealed;
    if (sealed == null) {
      if (c.name.isEmpty || c.name == 'Club') {
        return c.withInfo('Private club', '', locked: true);
      }
      if (c.isAdmin) {
        try {
          await _putInfo(c, await _clubEpoch(c), c.name, c.description);
        } on SocialException catch (e) {
          AppLog.add('club details', e);
        } on BackendError catch (e) {
          AppLog.add('club details', e);
        }
      }
      return c;
    }
    try {
      if (!await _social._clubKey(c.id, c.infoEpoch)) {
        return c.withInfo('Private club', '', locked: true);
      }
      final opened = await _step('account_content_open', {
        'scope': 'club/${c.id}',
        'epoch': c.infoEpoch,
        'item': _infoItem,
        'sealed': sealed,
      });
      final info = jsonDecode(
        utf8.decode(base64Decode(opened['body'] as String)),
      ) as Map<String, dynamic>;
      return c.withInfo(
        '${info['name'] ?? ''}',
        '${info['description'] ?? ''}',
      );
    } on SocialException catch (e) {
      AppLog.add('club details', e);
    } on BackendError catch (e) {
      AppLog.add('club details', e);
    } on FormatException catch (e) {
      AppLog.add('club details', e);
    }
    return c.withInfo('Private club', '', locked: true);
  }

  /// Seals a private club's name and description with the club key of [epoch] and sends them.
  Future<void> _putInfo(
    Club c,
    int epoch,
    String name,
    String description,
  ) async {
    if (epoch == 0 || !await _social._clubKey(c.id, epoch)) {
      throw const SocialException(
        'The club key has not reached this phone yet. It arrives when an admin next opens Waypoint.',
      );
    }
    final sealed = await _step('account_content_seal', {
      'scope': 'club/${c.id}',
      'epoch': epoch,
      'item': _infoItem,
      'body': base64Encode(
        utf8.encode(jsonEncode({'name': name, 'description': description})),
      ),
    });
    final r = await _call(
      'PUT',
      '/v1/clubs/${c.id}/info',
      body: {'sealed': sealed['sealed'], 'epoch': epoch},
    );
    if (r.status >= 300) throw _failed(r, 'club');
  }

  @override
  Future<List<Club>> myClubs() async {
    final list = await _clubs(await _ok('GET', '/v1/clubs', 'club'));
    // Admins keep members' keys up to date whenever their clubs are listed.
    for (final c in list.where((c) => c.isAdmin && c.locked)) {
      try {
        await _clubEpoch(c);
      } on SocialException catch (e) {
        AppLog.add('club keys', e);
      }
    }
    return list;
  }

  @override
  Future<List<Club>> searchClubs(String query) async {
    final q = query.trim();
    if (q.length < 2) return const [];
    return await _clubs(
      await _ok('GET', '/v1/clubs?q=${Uri.encodeQueryComponent(q)}', 'club'),
    );
  }

  @override
  Future<Club> club(String id) async {
    final c = await _read(
      Club.fromJson(await _ok('GET', '/v1/clubs/$id', 'club')),
    );
    if (c.isAdmin && c.locked) {
      try {
        await _clubEpoch(c);
      } on SocialException catch (e) {
        AppLog.add('club keys', e);
      }
    }
    return c;
  }

  @override
  Future<Club> createClub({
    required String name,
    required String description,
    required bool isPublic,
    required JoinPolicy policy,
  }) async {
    final n = name.trim();
    if (n.isEmpty) throw const SocialException('Give the club a name.');
    if (n.length > 60) {
      throw const SocialException('A club name is 60 characters at most.');
    }
    final made = await _step('account_club_new', {});
    final r = await _call(
      'POST',
      '/v1/clubs',
      body: {
        'public_key': made['public'],
        // A private club's name and description are sealed once its key exists, below.
        'name': isPublic ? n : '',
        'description': isPublic ? description.trim() : '',
        'public': isPublic,
        'join_policy': policy.name,
      },
    );
    if (r.status != 200 && r.status != 201) throw _failed(r, 'club');
    final club = Club.fromJson(r.body).withInfo(n, description.trim());
    // The club's own keys, sealed under your master key, stay with you as its founder.
    try {
      await _backend.prefsSet(
        _prefKey('clubkey', club.id),
        made['sealed'] as String,
      );
    } on BackendError catch (e) {
      AppLog.add('keep club keys', e);
    }
    if (club.locked) {
      await _putInfo(club, await _clubEpoch(club), n, description.trim());
    }
    notifyListeners();
    return club;
  }

  @override
  Future<void> editClub(
    Club club, {
    required String name,
    required String description,
    required JoinPolicy policy,
  }) async {
    final n = name.trim();
    if (n.isEmpty) throw const SocialException('Give the club a name.');
    // Refused only when there are sealed details this phone cannot open: changing them here
    // would replace a name it cannot see. A club with no details yet can be given a name.
    if (club.locked && club.nameLocked && club.infoSealed != null) {
      throw const SocialException(
        'The club key has not reached this phone yet, so its name cannot be changed here.',
      );
    }
    final r = await _call(
      'PUT',
      '/v1/clubs/${club.id}',
      body: {
        'name': club.locked ? '' : n,
        'description': club.locked ? '' : description.trim(),
        'join_policy': policy.name,
      },
    );
    if (r.status >= 300) throw _failed(r, 'club');
    if (club.locked) {
      await _putInfo(club, await _clubEpoch(club), n, description.trim());
    }
    notifyListeners();
  }

  @override
  Future<void> deleteClub(Club club) async {
    final r = await _call('DELETE', '/v1/clubs/${club.id}');
    if (r.status >= 300 && r.status != 404) throw _failed(r, 'club');
    notifyListeners();
  }

  @override
  Future<Club> join(Club club) async {
    final r = await _call('POST', '/v1/clubs/${club.id}/join');
    if (r.status == 403) {
      throw const SocialException(
        'This club is by invitation only. Ask one of its admins to invite you.',
      );
    }
    if (r.status != 200) throw _failed(r, 'club');
    final active = r.body['status'] == 'active';
    notifyListeners();
    return club.withStatus(
      active ? ClubStatus.active : ClubStatus.requested,
      role: ClubRole.member,
      members: active && !club.isMember ? club.members + 1 : club.members,
    );
  }

  @override
  Future<void> leave(Club club) async {
    final r = await _call('POST', '/v1/clubs/${club.id}/leave');
    if (r.status == 409) {
      throw const SocialException(
        'You own this club. Make another member the owner, or delete the club, before leaving.',
      );
    }
    if (r.status >= 300 && r.status != 404) throw _failed(r, 'club');
    notifyListeners();
  }

  @override
  Future<List<ClubMember>> members(
    Club club, {
    ClubStatus status = ClubStatus.active,
  }) async {
    final b = await _ok(
      'GET',
      '/v1/clubs/${club.id}/members?status=${status.name}',
      'club',
    );
    return [
      for (final m
          in (b['members'] as List? ?? const []).cast<Map<String, dynamic>>())
        ClubMember(
          username: m['username'] as String,
          displayName: safeText(m['display_name'] as String?, max: 40),
          role: ClubRole.of(m['role'] as String?),
          sinceMs: (m['since_ms'] as num?)?.toInt() ?? 0,
        ),
    ];
  }

  @override
  Future<void> memberAction(Club club, String username, String action) async {
    final who = username.trim().replaceFirst(RegExp('^@'), '');
    if (who.isEmpty) throw const SocialException('Type a username.');
    final r = await _call(
      'POST',
      '/v1/clubs/${club.id}/members/${Uri.encodeComponent(who)}/$action',
    );
    if (r.status == 404) {
      throw SocialException(
        action == 'invite'
            ? 'There is no one called @$who.'
            : '@$who is not waiting for that.',
      );
    }
    if (r.status == 409) {
      throw SocialException('@$who is already in the club or has asked.');
    }
    if (r.status >= 300) throw _failed(r, 'club');
    // A new member needs the club key; a removed one means a new key for those who stay.
    if (club.locked && (action == 'approve' || action == 'remove')) {
      try {
        await _clubEpoch(club);
      } on SocialException catch (e) {
        AppLog.add('club keys', e);
      }
    }
    notifyListeners();
  }

  // ---- club keys ----

  /// Seals [scope]'s key to whichever members' keys check out; returns the envelopes and the
  /// usernames left out (they get it next time, once their keys are published and trusted).
  Future<(List<Map<String, Object?>>, List<String>)> _sealClub(
    String scope,
    int epoch,
    List<String> usernames,
  ) async {
    final recipients = <Map<String, Object?>>[];
    final leftOut = <String>[];
    for (final u in usernames) {
      final r = await _social._recipient(u);
      if (r == null) {
        leftOut.add(u);
      } else {
        recipients.add(r);
      }
    }
    if (recipients.isEmpty) return (<Map<String, Object?>>[], leftOut);
    final sealed = await _step('account_group_seal', {
      'scope': scope,
      'epoch': epoch,
      'account_id': _s.accountId,
      'recipients': recipients,
    });
    leftOut.addAll((sealed['refused'] as List? ?? const []).cast<String>());
    return (
      [
        for (final e
            in (sealed['envelopes'] as List).cast<Map<String, dynamic>>())
          Map<String, Object?>.from(e),
      ],
      leftOut,
    );
  }

  /// For an admin: the club's current key epoch, starting the first one or the next one (after
  /// someone left) and handing the key to members who do not have it yet.
  Future<int> _clubEpoch(Club club) async {
    final scope = 'club/${club.id}';
    final st = await _ok('GET', '/v1/clubs/${club.id}/keys/status', 'club');
    final epoch = (st['epoch'] as num?)?.toInt() ?? 0;
    if (epoch == 0 || st['needs_rotation'] == true) {
      final next = epoch + 1;
      final all = await members(club);
      final names = {_s.username, ...all.map((m) => m.username)}.toList();
      await _step('account_group_new', {'scope': scope, 'epoch': next});
      final (envelopes, _) = await _sealClub(scope, next, names);
      final r = await _call(
        'POST',
        '/v1/clubs/${club.id}/keys',
        body: {'epoch': next, 'envelopes': envelopes},
      );
      // 409: another admin made it first; use theirs.
      if (r.status == 409) return _clubEpoch(club);
      if (r.status >= 300) throw _failed(r, 'club');
      // The details follow the key, so members who join from now on can read them.
      if (club.locked && !club.nameLocked && club.infoSealed != null) {
        try {
          await _putInfo(club, next, club.name, club.description);
        } on SocialException catch (e) {
          AppLog.add('club details', e);
        }
      }
      return next;
    }
    final missing = (st['missing'] as List? ?? const []).cast<String>();
    if (missing.isNotEmpty && await _social._clubKey(club.id, epoch)) {
      final (envelopes, _) = await _sealClub(scope, epoch, missing);
      if (envelopes.isNotEmpty) {
        final r = await _call(
          'PUT',
          '/v1/clubs/${club.id}/keys/$epoch',
          body: {'envelopes': envelopes},
        );
        if (r.status >= 300 && r.status != 409) throw _failed(r, 'club');
      }
    }
    return epoch;
  }

  /// Opens every club key envelope addressed to you that this phone does not hold yet; returns
  /// the newest epoch held, or 0.
  Future<int> _clubKeys(String clubId) async {
    final scope = 'club/$clubId';
    final b = await _ok('GET', '/v1/clubs/$clubId/keys', 'club');
    var newest = 0;
    for (final env
        in (b['keys'] as List? ?? const []).cast<Map<String, dynamic>>()) {
      final epoch = (env['epoch'] as num?)?.toInt() ?? 0;
      if (epoch <= 0) continue;
      final has = await _step('account_group_has', {
        'scope': scope,
        'epoch': epoch,
      });
      if (has['has'] != true &&
          !await _social._openClubEnvelope(scope, epoch, env)) {
        continue;
      }
      newest = max(newest, epoch);
    }
    return newest;
  }

  /// The epoch to lock something new for a private club with: an admin's current one, or the
  /// newest key a member holds.
  Future<int> _lockEpoch(Club club) async {
    final epoch = club.isAdmin
        ? await _clubEpoch(club)
        : await _clubKeys(club.id);
    if (epoch == 0 || !await _social._clubKey(club.id, epoch)) {
      throw const SocialException(
        'The club key has not reached this phone yet. It arrives when an admin next opens Waypoint.',
      );
    }
    return epoch;
  }

  // ---- club posts ----

  @override
  Future<List<FeedPost>> clubPosts(Club club, {int? before}) async {
    final q = before == null ? '' : '?before=$before';
    final b = await _ok('GET', '/v1/clubs/${club.id}/posts$q', 'club');
    final out = <FeedPost>[];
    for (final p
        in (b['posts'] as List? ?? const []).cast<Map<String, dynamic>>()) {
      final post = await _social._open(p);
      if (post.lock != PostLock.broken) out.add(post);
    }
    return out;
  }

  @override
  Future<void> shareToClub(Club club, LogItem item) async {
    if (!club.isMember) {
      throw const SocialException('Join the club to share with it.');
    }
    // Sharing the same activity again replaces the club's post instead of adding a second one.
    final key = _prefKey('clubpost', '${club.id}:${item.id}');
    String? before;
    try {
      final v = (await _backend.prefsGet())[key];
      if (v != null && v.isNotEmpty) before = v;
    } on BackendError catch (e) {
      AppLog.add('club share', e);
    }
    final id = before ?? newItemId();
    final audience = 'club:${club.id}';
    // The same post as for followers: words, the route with your privacy zones, photos and maps.
    // An open club's post can be read without a key: its ends are hidden as for Anyone.
    final shared = await _social._shareBody(
      item,
      id,
      own: true,
      public: !club.locked,
    );
    final json = shared.toJson();
    // Marked sensitive by you (the photo check warned you): the club's post keeps the mark too.
    if (_social.sensitiveShares.contains(item.id) ||
        (_social.extras?.of(item.id).sensitive ?? false)) {
      json['sensitive'] = true;
    }
    final plain = utf8.encode(jsonEncode(json));
    final int epoch;
    final String body;
    if (club.locked) {
      epoch = await _lockEpoch(club);
      body =
          (await _step('account_content_seal', {
                'scope': 'club/${club.id}',
                'epoch': epoch,
                'item': id,
                'body': base64Encode(plain),
              }))['sealed']
              as String;
    } else {
      epoch = 0;
      body = base64Encode(plain);
    }
    final fields = {
      'kind': 'post',
      'id': id,
      'post_kind': 'activity',
      'audience': audience,
      'epoch': epoch,
      'body': body,
    };
    final sig = await _step('account_sign', fields);
    final r = await _versionedWrite(
      'PUT',
      '/v1/posts/$id',
      {
        'kind': 'activity',
        'audience': audience,
        'epoch': epoch,
        'body': body,
        'signature': sig['signature'],
      },
      fields,
      kind: 'post',
      id: id,
    );
    if (r.status == 403) {
      throw const SocialException('Only members can share with this club.');
    }
    if (r.status != 200 && r.status != 201 && r.status != 204) {
      throw _failed(r, 'post');
    }
    try {
      await _backend.prefsSet(key, id);
    } on BackendError catch (e) {
      AppLog.add('club share', e);
    }
    notifyListeners();
  }

  @override
  Future<List<BoardRow>> board(
    Club club,
    BoardPeriod period,
    BoardMeasure by,
  ) async {
    final from = period.start(DateTime.now());
    final posts = <FeedPost>[];
    int? before;
    // Club posts newest first, until they are older than the period (at most 10 pages).
    for (var page = 0; page < 10; page++) {
      final got = await clubPosts(club, before: before);
      if (got.isEmpty) break;
      posts.addAll(got);
      before = got.last.createdMs;
      if (before < from.millisecondsSinceEpoch) break;
    }
    return clubBoard(posts, from, by: by);
  }

  // ---- events ----

  Future<ClubEvent> _openEvent(Map<String, dynamic> e) async {
    final id = e['id'] as String;
    final clubId = e['club_id'] as String?;
    final epoch = (e['epoch'] as num?)?.toInt() ?? 0;
    final body = e['body'] as String? ?? '';
    final owner = e['owner'] as String? ?? '';
    Map<String, dynamic>? j;
    try {
      if (epoch == 0) {
        j = jsonDecode(utf8.decode(base64Decode(body))) as Map<String, dynamic>;
      } else if (clubId != null && await _social._clubKey(clubId, epoch)) {
        final opened = await _backend.accountStep('account_content_open', {
          'scope': 'club/$clubId',
          'epoch': epoch,
          'item': id,
          'sealed': body,
        });
        j = jsonDecode(
          utf8.decode(base64Decode(opened['body'] as String)),
        ) as Map<String, dynamic>;
      }
    } on BackendError catch (err) {
      AppLog.add('open event', err);
    } on FormatException catch (err) {
      AppLog.add('read event', err);
    } on TypeError catch (err) {
      AppLog.add('read event', err);
    }
    final cleanTitle = safeText(j?['title'] as String?, max: 120);
    final title = cleanTitle.isEmpty ? null : cleanTitle;
    return ClubEvent(
      id: id,
      clubId: clubId,
      owner: owner,
      startsMs: (e['starts_ms'] as num?)?.toInt() ?? 0,
      endsMs: (e['ends_ms'] as num?)?.toInt() ?? 0,
      going: (e['going'] as num?)?.toInt() ?? 0,
      rsvp: Rsvp.of(e['my_rsvp'] as String?),
      mine: owner == _s.username,
      title: title == null || title.isEmpty ? null : title,
      place: safeText(j?['place'] as String?, max: 200),
      details: safeText(j?['details'] as String?, max: 4000, multiline: true),
      pin: _pinOf(j?['pin']),
    );
  }

  static (double, double)? _pinOf(Object? p) {
    if (p is! List || p.length != 2 || p[0] is! num || p[1] is! num) {
      return null;
    }
    final lat = (p[0] as num).toDouble(), lon = (p[1] as num).toDouble();
    if (lat.abs() > 90 || lon.abs() > 180) return null;
    return (lat, lon);
  }

  Future<List<ClubEvent>> _eventList(Map<String, dynamic> b) async => [
    for (final e
        in (b['events'] as List? ?? const []).cast<Map<String, dynamic>>())
      await _openEvent(e),
  ];

  @override
  Future<List<ClubEvent>> events(Club club) async =>
      _eventList(await _ok('GET', '/v1/clubs/${club.id}/events', 'club'));

  @override
  Future<List<ClubEvent>> upcoming() async =>
      _eventList(await _ok('GET', '/v1/events', 'event'));

  @override
  Future<ClubEvent> saveEvent(
    Club club, {
    String? id,
    required String title,
    required String place,
    required String details,
    required DateTime starts,
    required DateTime ends,
    (double, double)? pin,
  }) async {
    final t = title.trim();
    if (t.isEmpty) throw const SocialException('Give the event a title.');
    if (!ends.isAfter(starts)) {
      throw const SocialException('The event has to end after it starts.');
    }
    if (!club.isAdmin) {
      throw const SocialException('Only the club\'s admins can plan events.');
    }
    final eventId = id ?? newItemId();
    final plain = utf8.encode(
      jsonEncode({
        'v': 1,
        'title': t,
        'place': place.trim(),
        'details': details.trim(),
        // Five decimals is about a metre.
        if (pin != null)
          'pin': [
            double.parse(pin.$1.toStringAsFixed(5)),
            double.parse(pin.$2.toStringAsFixed(5)),
          ],
      }),
    );
    final int epoch;
    final String body;
    if (club.locked) {
      epoch = await _lockEpoch(club);
      body =
          (await _step('account_content_seal', {
                'scope': 'club/${club.id}',
                'epoch': epoch,
                'item': eventId,
                'body': base64Encode(plain),
              }))['sealed']
              as String;
    } else {
      epoch = 0;
      body = base64Encode(plain);
    }
    final fields = {
      'kind': 'event',
      'id': eventId,
      'audience': 'club:${club.id}',
      'epoch': epoch,
      'starts_ms': starts.millisecondsSinceEpoch,
      'ends_ms': ends.millisecondsSinceEpoch,
      'body': body,
    };
    final sig = await _ownerSig(fields);
    final r = await _versionedWrite(
      'PUT',
      '/v1/events/$eventId',
      {
        'audience': 'club:${club.id}',
        'epoch': epoch,
        'body': body,
        'starts_ms': starts.millisecondsSinceEpoch,
        'ends_ms': ends.millisecondsSinceEpoch,
        'signature': ?sig,
      },
      fields,
      kind: 'event',
      id: eventId,
    );
    if (r.status >= 300) throw _failed(r, 'event');
    notifyListeners();
    return ClubEvent(
      id: eventId,
      clubId: club.id,
      owner: _s.username,
      startsMs: starts.millisecondsSinceEpoch,
      endsMs: ends.millisecondsSinceEpoch,
      going: 0,
      mine: true,
      title: t,
      place: place.trim(),
      details: details.trim(),
      pin: pin,
    );
  }

  @override
  Future<void> deleteEvent(ClubEvent event) async {
    final r = await _versionedDelete(
      '/v1/events/${event.id}',
      kind: 'event',
      id: event.id,
    );
    if (r.status >= 300 && r.status != 404) throw _failed(r, 'event');
    notifyListeners();
  }

  @override
  Future<ClubEvent> rsvp(ClubEvent event, Rsvp answer) async {
    final r = await _call(
      'PUT',
      '/v1/events/${event.id}/rsvp',
      body: {'status': answer.name},
    );
    if (r.status >= 300) throw _failed(r, 'event');
    notifyListeners();
    return event.withRsvp(answer);
  }

  @override
  Future<EventPeople> people(ClubEvent event) async {
    final b = await _ok('GET', '/v1/events/${event.id}/rsvps', 'event');
    return EventPeople(
      (b['going'] as List? ?? const []).cast<String>(),
      (b['maybe'] as List? ?? const []).cast<String>(),
    );
  }

  // ---- challenges ----

  Future<List<ActivitySummary>> _activities() async {
    try {
      return [for (final i in await _backend.list()) i.summary];
    } on BackendError catch (e) {
      AppLog.add('challenge progress', e);
      return const [];
    }
  }

  /// Signs and sends your total for [c].
  Future<void> _enter(Challenge c, int value) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final sig = await _step('account_sign', {
      'kind': 'entry',
      'challenge_id': c.id,
      'value': value,
      'updated_ms': now,
    });
    final r = await _call(
      'PUT',
      '/v1/challenges/${c.id}/entry',
      body: {
        'display_name': _myName,
        'value': value,
        'updated_ms': now,
        'signature': sig['signature'],
      },
    );
    if (r.status == 409) {
      throw const SocialException('This challenge has ended.');
    }
    if (r.status >= 300) throw _failed(r, 'challenge');
    try {
      await _backend.prefsSet(_prefKey('entry', c.id), '$value');
    } on BackendError catch (e) {
      AppLog.add('remember challenge entry', e);
    }
  }

  @override
  Future<List<Challenge>> challenges() async {
    final b = await _ok('GET', '/v1/challenges', 'challenge');
    final list = [
      for (final c
          in (b['challenges'] as List? ?? const [])
              .cast<Map<String, dynamic>>())
        await _readChallenge(Challenge.fromJson(c)),
    ];
    final acts = await _activities();
    Map<String, String> prefs = const {};
    try {
      prefs = await _backend.prefsGet();
    } on BackendError catch (e) {
      AppLog.add('challenge entries', e);
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final out = <Challenge>[];
    for (final c in list) {
      final value = challengeProgress(c, acts);
      // Your total on the server follows your activities: sent again when it changed.
      if (c.joined &&
          !c.ended(now - 86400000) &&
          prefs[_prefKey('entry', c.id)] != '$value') {
        try {
          await _enter(c, value);
        } on SocialException catch (e) {
          AppLog.add('update challenge entry', e);
        }
      }
      out.add(c.copyWith(value: value));
    }
    await _noteDone(out, prefs);
    return out;
  }

  /// Notes challenges you joined and finished, once each, for the challenges medals.
  Future<void> _noteDone(List<Challenge> list, Map<String, String> prefs) async {
    Map<String, dynamic> done;
    try {
      done = jsonDecode(prefs[ClubService.doneChallengesPref] ?? '{}') as Map<String, dynamic>;
    } on FormatException {
      done = {};
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    var added = false;
    for (final c in list) {
      if (c.joined && c.done && !done.containsKey(c.id)) {
        done[c.id] = now;
        added = true;
      }
    }
    if (!added) return;
    try {
      await _backend.prefsSet(ClubService.doneChallengesPref, jsonEncode(done));
      onChallengeDone?.call();
    } on BackendError catch (e) {
      AppLog.add('challenge medals', e);
    }
  }

  /// Opens a private club challenge's sealed title with the club key; "Club challenge" without it.
  Future<Challenge> _readChallenge(Challenge c) async {
    final sealed = c.titleSealed;
    final club = c.clubId;
    if (sealed == null || club == null) return c;
    try {
      if (await _social._clubKey(club, c.titleEpoch)) {
        final opened = await _step('account_content_open', {
          'scope': 'club/$club',
          'epoch': c.titleEpoch,
          'item': 'challenge/${c.id}',
          'sealed': sealed,
        });
        return c.copyWith(
          title: safeText(
            utf8.decode(base64Decode(opened['body'] as String)),
            max: 80,
          ),
        );
      }
    } on SocialException catch (e) {
      AppLog.add('challenge title', e);
    } on BackendError catch (e) {
      AppLog.add('challenge title', e);
    }
    return c.copyWith(title: 'Club challenge');
  }

  @override
  Future<Challenge> createChallenge({
    required String title,
    required ChallengeKind kind,
    required String sport,
    required int target,
    required DateTime starts,
    required DateTime ends,
    String? clubId,
  }) async {
    final t = await _kept(title);
    if (t.isEmpty) throw const SocialException('Give the challenge a name.');
    if (target <= 0) throw const SocialException('Set a target above zero.');
    if (!ends.isAfter(starts)) {
      throw const SocialException('The challenge has to end after it starts.');
    }
    final id = newItemId();
    // In a private club the title goes only sealed with the club key.
    Map<String, Object?> sealedTitle = const {};
    if (clubId != null) {
      final club = await this.club(clubId);
      if (!club.isAdmin) {
        throw const SocialException(
          'Only the club\'s admins can start a challenge for it.',
        );
      }
      if (club.locked) {
        final epoch = await _lockEpoch(club);
        final s = await _step('account_content_seal', {
          'scope': 'club/$clubId',
          'epoch': epoch,
          'item': 'challenge/$id',
          'body': base64Encode(utf8.encode(t)),
        });
        sealedTitle = {'title_sealed': s['sealed'], 'title_epoch': epoch};
      }
    }
    final shownTitle = sealedTitle.isEmpty ? t : '';
    final sig = await _ownerSig({
      'kind': 'challenge',
      'id': id,
      'title': shownTitle,
      'title_sealed': sealedTitle['title_sealed'] ?? '',
      'title_epoch': sealedTitle['title_epoch'] ?? 0,
      'challenge_kind': kind.wire,
      'sport': sport,
      'target': target,
      'starts_ms': starts.millisecondsSinceEpoch,
      'ends_ms': ends.millisecondsSinceEpoch,
      'club_id': clubId ?? '',
    });
    final r = await _call(
      'POST',
      '/v1/challenges',
      body: {
        'id': id,
        'title': shownTitle,
        ...sealedTitle,
        'kind': kind.wire,
        'sport': sport,
        'target': target,
        'starts_ms': starts.millisecondsSinceEpoch,
        'ends_ms': ends.millisecondsSinceEpoch,
        'club_id': ?clubId,
        'signature': ?sig,
      },
    );
    if (r.status == 403) {
      throw const SocialException(
        'Only the club\'s admins can start a challenge for it.',
      );
    }
    if (r.status != 200 && r.status != 201) throw _failed(r, 'challenge');
    final c = Challenge(
      id: id,
      title: t,
      kind: kind,
      sport: sport,
      target: target,
      startsMs: starts.millisecondsSinceEpoch,
      endsMs: ends.millisecondsSinceEpoch,
      entrants: 0,
      joined: false,
      clubId: clubId,
    );
    notifyListeners();
    return joinChallenge(c);
  }

  @override
  Future<Challenge> joinChallenge(Challenge c) async {
    final value = challengeProgress(c, await _activities());
    await _enter(c, value);
    notifyListeners();
    return c.copyWith(
      joined: true,
      value: value,
      entrants: c.joined ? c.entrants : c.entrants + 1,
    );
  }

  @override
  Future<void> leaveChallenge(Challenge c) async {
    final r = await _call('DELETE', '/v1/challenges/${c.id}/entry');
    if (r.status >= 300 && r.status != 404) throw _failed(r, 'challenge');
    try {
      await _backend.prefsSet(_prefKey('entry', c.id), '');
    } on BackendError catch (e) {
      AppLog.add('forget challenge entry', e);
    }
    notifyListeners();
  }

  @override
  Future<List<Standing>> standings(Challenge c) async {
    final b = await _ok('GET', '/v1/challenges/${c.id}/standings', 'challenge');
    return [
      for (final s
          in (b['rows'] as List? ?? const []).cast<Map<String, dynamic>>())
        Standing(
          rank: (s['rank'] as num?)?.toInt() ?? 0,
          name: safeText(s['display_name'] as String?, max: 40),
          value: (s['value'] as num?)?.toInt() ?? 0,
          done: s['done'] == true,
          mine: s['mine'] == true,
        ),
    ];
  }

  // ---- segments ----

  /// The day of [ms] as YYYY-MM-DD, in local time.
  static String _day(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int n) => n.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)}';
  }

  @override
  Future<List<SegmentEffort>> segmentsOn(String activityId) async {
    final ActivitySummary a;
    try {
      a = await _backend.get(activityId);
    } on BackendError catch (e) {
      throw SocialException(e.message);
    }
    if (a.track.length < 2 || a.charts.elapsedS.length < 2) return const [];
    var box = (90.0, 180.0, -90.0, -180.0);
    for (final (lat, lon) in a.track) {
      box = (
        min(box.$1, lat),
        min(box.$2, lon),
        max(box.$3, lat),
        max(box.$4, lon),
      );
    }
    // The server answers for areas up to 2 degrees across, and rounding to whole cells can add a
    // tenth; bigger activities are rare.
    if (box.$3 - box.$1 > 1.9 || box.$4 - box.$2 > 1.9) return const [];
    final b = await _ok('GET', '/v1/segments?bbox=${_boxText(box)}', 'segment');
    Map<String, String> prefs = const {};
    try {
      prefs = await _backend.prefsGet();
    } on BackendError catch (e) {
      AppLog.add('segment efforts', e);
    }
    final out = <SegmentEffort>[];
    for (final s
        in (b['segments'] as List? ?? const []).cast<Map<String, dynamic>>()) {
      final seg = Segment.fromJson(s);
      if (seg.sport != a.sport) continue;
      final ms = matchSegment(seg.points, a.track, a.charts.elapsedS);
      if (ms == null) continue;
      final kept = prefs[_prefKey('effort', '$activityId:${seg.id}')];
      out.add(
        SegmentEffort(
          segment: seg,
          activityId: activityId,
          elapsedMs: ms,
          day: _day(a.startMs),
          publishedId: kept == null || kept.isEmpty ? null : kept,
        ),
      );
    }
    return out;
  }

  @override
  Future<SegmentEffort> publishEffort(SegmentEffort e) async {
    final id = e.publishedId ?? newItemId();
    final fields = {
      'kind': 'effort',
      'id': id,
      'segment_id': e.segment.id,
      'elapsed_ms': e.elapsedMs,
      'day': e.day,
    };
    final sig = await _step('account_sign', fields);
    final r = await _versionedWrite(
      'PUT',
      '/v1/segments/${e.segment.id}/efforts/$id',
      {
        'elapsed_ms': e.elapsedMs,
        'day': e.day,
        'display_name': _myName,
        'signature': sig['signature'],
      },
      fields,
      kind: 'effort',
      id: id,
      parent: e.segment.id,
    );
    if (r.status == 422) {
      throw const SocialException(
        'That time is faster than is believable for this sport, so it was not published.',
      );
    }
    if (r.status >= 300) throw _failed(r, 'segment');
    try {
      await _backend.prefsSet(
        _prefKey('effort', '${e.activityId}:${e.segment.id}'),
        id,
      );
    } on BackendError catch (err) {
      AppLog.add('remember effort', err);
    }
    return e.withPublished(id);
  }

  @override
  Future<SegmentEffort> withdrawEffort(SegmentEffort e) async {
    final id = e.publishedId;
    if (id == null) return e;
    final r = await _versionedDelete(
      '/v1/segments/${e.segment.id}/efforts/$id',
      kind: 'effort',
      id: id,
      parent: e.segment.id,
    );
    if (r.status >= 300 && r.status != 404) throw _failed(r, 'segment');
    try {
      await _backend.prefsSet(
        _prefKey('effort', '${e.activityId}:${e.segment.id}'),
        '',
      );
    } on BackendError catch (err) {
      AppLog.add('forget effort', err);
    }
    return e.withPublished(null);
  }

  @override
  Future<List<SegmentRow>> leaderboard(Segment s, String period) async {
    final b = await _ok(
      'GET',
      '/v1/segments/${s.id}/leaderboard?period=$period',
      'segment',
    );
    return [
      for (final r
          in (b['rows'] as List? ?? const []).cast<Map<String, dynamic>>())
        SegmentRow(
          rank: (r['rank'] as num?)?.toInt() ?? 0,
          effortId: r['effort_id'] as String? ?? '',
          name: safeText(r['display_name'] as String?, max: 40),
          elapsedMs: (r['elapsed_ms'] as num?)?.toInt() ?? 0,
          day: r['day'] as String? ?? '',
          mine: r['mine'] == true,
        ),
    ];
  }

  @override
  Future<Segment> createSegment({
    required String name,
    required String sport,
    required List<(double, double)> points,
  }) async {
    final n = await _kept(name);
    if (n.isEmpty) throw const SocialException('Give the segment a name.');
    var length = 0.0;
    for (var i = 1; i < points.length; i++) {
      length += _metres(points[i - 1], points[i]);
    }
    if (points.length < 2 || length < 100 || length > 100000) {
      throw const SocialException(
        'A segment is between 100 m and 100 km long.',
      );
    }
    // At most 5000 points; a few hundred are plenty to follow a road or trail.
    final step = points.length <= 1000 ? 1 : (points.length / 1000).ceil();
    final kept = [
      for (var i = 0; i < points.length; i += step) points[i],
      if ((points.length - 1) % step != 0) points.last,
    ];
    final id = newItemId();
    final line = [
      for (final (lat, lon) in kept) [lat, lon],
    ];
    final fields = {
      'kind': 'segment',
      'id': id,
      'name': n,
      'sport': sport,
      'points': line,
    };
    final sig = await _ownerSig(fields);
    final r = await _versionedWrite(
      'POST',
      '/v1/segments',
      {
        'id': id,
        'name': n,
        'sport': sport,
        'points': line,
        'signature': ?sig,
      },
      fields,
      kind: 'segment',
      id: id,
    );
    if (r.status != 200 && r.status != 201) throw _failed(r, 'segment');
    return Segment(
      id: id,
      name: n,
      sport: sport,
      points: kept,
      distanceM: length,
      createdBy: _s.username,
    );
  }

  @override
  void dispose() {
    _social.removeListener(notifyListeners);
    super.dispose();
  }
}
