import 'public_routes.dart';

import 'safe_text.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'account_service.dart';
import 'analysis.dart' show trimEnds;
import 'backend.dart';
import 'diagnostics.dart';
import 'map_store.dart';
import 'personal_bests.dart';
import 'models.dart';
import 'post_media.dart';
import 'privacy_zones.dart';
import 'private_follows.dart';
import 'profile_service.dart';
import 'weeks.dart';
import 'workout.dart';

part 'club_service.dart';
part 'live_share.dart';

/// Who can see a shared activity (social plan, "Who sees an activity").
enum Audience {
  /// Kept on the phone and in the locked backup only. The default.
  onlyYou('Only you'),

  /// Locked with your follower key; only approved followers can open it.
  followers('Followers'),

  /// Public, with its route and times.
  anyone('Anyone');

  const Audience(this.label);
  final String label;

  String get wire => this == Audience.anyone ? 'public' : 'followers';

  static Audience fromWire(String s) =>
      s == 'public' ? Audience.anyone : Audience.followers;
}

/// The part of an activity that is shared. Built on the phone: the first and last 200 m of the
/// route are always cut off, so the true start and end (often home) never leave it.
class SharedActivity {
  const SharedActivity({
    required this.name,
    required this.sport,
    required this.startMs,
    required this.distanceM,
    required this.movingS,
    required this.elapsedS,
    required this.ascentM,
    required this.avgHr,
    required this.maxHr,
    required this.efforts,
    required this.track,
    this.manual = false,
    this.routeHidden = false,
    this.segments = const [],
    this.text = '',
    this.media = const [],
    this.show = const RouteShow(),
    this.maps = const [],
    this.strength,
    this.sensitive = false,
  });

  /// A strength workout's exercises, sets and volume (Stage 5); null for other sports. Older
  /// apps ignore it and show a plain Strength card.
  final SharedStrength? strength;

  /// The poster marked it sensitive (the photo check warned them): blurred for everyone.
  final bool sensitive;

  final String name;
  final String sport;
  final int startMs;
  final double distanceM;
  final double movingS;
  final double elapsedS;
  final double ascentM;
  final int? avgHr;
  final int? maxHr;

  /// Personal bests set in this activity (all-time fastest at a distance).
  final int efforts;
  final List<(double, double)> track;
  final bool manual;

  /// The activity had a route but it was too short to share once the first and last
  /// [hiddenEnds] m are cut, so none is shared (the cut ends would be all of it).
  final bool routeHidden;

  /// The route in pieces, where privacy zones cut it; empty means [track] is the one piece.
  final List<List<(double, double)>> segments;

  /// What you wrote about it.
  final String text;

  /// Photos and videos, in the order chosen.
  final List<PostMediaItem> media;

  /// What the post shows of the route.
  final RouteShow show;

  /// The pictures of the route on a map (light, then dark), when [show] asks for a map.
  final List<PostMediaItem> maps;

  /// The route's pieces to draw.
  List<List<(double, double)>> get pieces =>
      segments.isNotEmpty ? segments : (track.length > 1 ? [track] : const []);

  /// The map picture for a theme, if there is one.
  PostMediaItem? mapFor({required bool dark}) {
    if (show.kind != RouteShowKind.map || maps.isEmpty) return null;
    return maps.firstWhere((m) => m.dark == dark, orElse: () => maps.first);
  }

  SharedActivity withMedia(
    List<PostMediaItem> media,
    List<PostMediaItem> maps,
  ) => SharedActivity(
    name: name,
    sport: sport,
    startMs: startMs,
    distanceM: distanceM,
    movingS: movingS,
    elapsedS: elapsedS,
    ascentM: ascentM,
    avgHr: avgHr,
    maxHr: maxHr,
    efforts: efforts,
    track: track,
    manual: manual,
    routeHidden: routeHidden,
    segments: segments,
    text: text,
    media: media,
    show: show,
    maps: maps,
    strength: strength,
  );

  /// Points kept in a shared route: enough for the map, small enough for a quick feed.
  static const maxPoints = 400;

  /// Metres cut from each end of a shared route.
  static const hiddenEnds = 200.0;

  /// [route] is the route as privacy allows ([PrivacyStore.apply]); without it the first and last
  /// [hiddenEnds] m are cut. With [show] set to no route, none of it is included.
  factory SharedActivity.of(
    ActivitySummary s, {
    List<List<(double, double)>>? route,
    RouteShow show = const RouteShow(),
    String text = '',
    String? id,
  }) {
    // The personal bests it holds, not the splits every activity has.
    final bests = id == null ? 0 : PersonalBests.of(id).length;
    if (route != null || show.kind == RouteShowKind.none) {
      final pieces = show.kind == RouteShowKind.none
          ? const <List<(double, double)>>[]
          : route!;
      return SharedActivity(
        name: s.name,
        sport: s.sport,
        startMs: s.startMs,
        distanceM: s.distanceM,
        movingS: s.movingS,
        elapsedS: s.elapsedS,
        ascentM: s.elevationGainM,
        avgHr: s.avgHr?.round(),
        maxHr: s.maxHr?.round(),
        efforts: bests,
        track: pieces.length == 1
            ? pieces.first
            : [for (final p in pieces) ...p],
        segments: pieces.length > 1 ? pieces : const [],
        manual: s.manual,
        strength: SharedStrength.of(s),
        routeHidden:
            show.kind != RouteShowKind.none &&
            s.track.length > 1 &&
            pieces.isEmpty,
        show: show,
        text: text,
      );
    }
    final cut = s.track.length > 1 ? trimEnds(s.track, hiddenEnds) : s.track;
    final routeHidden = s.track.length > 1 && cut.length < 2;
    final step = cut.length <= maxPoints ? 1 : (cut.length / maxPoints).ceil();
    return SharedActivity(
      name: s.name,
      sport: s.sport,
      startMs: s.startMs,
      distanceM: s.distanceM,
      movingS: s.movingS,
      elapsedS: s.elapsedS,
      ascentM: s.elevationGainM,
      avgHr: s.avgHr?.round(),
      maxHr: s.maxHr?.round(),
      efforts: bests,
      track: routeHidden
          ? const []
          : [for (var i = 0; i < cut.length; i += step) cut[i]],
      manual: s.manual,
      strength: SharedStrength.of(s),
      routeHidden: routeHidden,
    );
  }

  bool get usesPace => const {'run', 'walk', 'hike', 'swim'}.contains(sport);

  Map<String, Object?> toJson() => {
    'v': 1,
    'name': name,
    'sport': sport,
    'start_ms': startMs,
    'distance_m': distanceM,
    'moving_s': movingS,
    'elapsed_s': elapsedS,
    'ascent_m': ascentM,
    'avg_hr': avgHr,
    'max_hr': maxHr,
    'efforts': efforts,
    'manual': manual,
    'route_hidden': routeHidden,
    // Five decimals is about a metre: plenty for a map, and it keeps the body small.
    'track': [
      if (segments.isEmpty)
        for (final (lat, lon) in track) _point(lat, lon),
    ],
    if (segments.isNotEmpty)
      'segments': [
        for (final p in segments)
          [for (final (lat, lon) in p) _point(lat, lon)],
      ],
    if (text.isNotEmpty) 'text': text,
    if (media.isNotEmpty) 'media': [for (final m in media) m.toJson()],
    'show': show.toJson(),
    if (maps.isNotEmpty) 'maps': [for (final m in maps) m.toJson()],
    if (strength != null) 'strength': strength!.toJson(),
  };

  static List<double> _point(double lat, double lon) => [
    double.parse(lat.toStringAsFixed(5)),
    double.parse(lon.toStringAsFixed(5)),
  ];

  static List<(double, double)> _points(Object? pts) => [
    for (final p in (pts as List?) ?? const [])
      if (p is List && p.length == 2 && p[0] is num && p[1] is num)
        ((p[0] as num).toDouble(), (p[1] as num).toDouble()),
  ];

  static SharedActivity fromJson(Map<String, dynamic> j) {
    double n(String k) => (j[k] as num?)?.toDouble() ?? 0;
    final pts = (j['track'] as List?) ?? const [];
    return SharedActivity(
      // Written by someone else and opened on this phone: cleaned before it is shown.
      name: safeText(j['name'] as String?, max: 120).isNotEmpty
          ? safeText(j['name'] as String?, max: 120)
          : 'Activity',
      sport: j['sport'] as String? ?? 'run',
      startMs: (j['start_ms'] as num?)?.toInt() ?? 0,
      distanceM: n('distance_m'),
      movingS: n('moving_s'),
      elapsedS: n('elapsed_s'),
      ascentM: n('ascent_m'),
      avgHr: (j['avg_hr'] as num?)?.toInt(),
      maxHr: (j['max_hr'] as num?)?.toInt(),
      efforts: (j['efforts'] as num?)?.toInt() ?? 0,
      manual: j['manual'] == true,
      routeHidden: j['route_hidden'] == true,
      track: _points(pts).isNotEmpty
          ? _points(pts)
          : [
              for (final seg in (j['segments'] as List? ?? const []))
                ..._points(seg),
            ],
      segments: [
        for (final seg in (j['segments'] as List? ?? const []))
          if (_points(seg).length > 1) _points(seg),
      ],
      text: safeText(j['text'] as String?, max: 4000, multiline: true),
      media: [
        for (final m in (j['media'] as List? ?? const []).take(maxPostMedia))
          ?PostMediaItem.fromJson(m),
      ],
      show: RouteShow.fromJson(j['show']),
      maps: [
        for (final m in (j['maps'] as List? ?? const []).take(2))
          ?PostMediaItem.fromJson(m),
      ],
      strength: SharedStrength.fromJson(j['strength']),
      sensitive: j['sensitive'] == true,
    );
  }
}

/// What a shared strength workout shows: each exercise with its number of sets and best set,
/// the total sets and the volume. Kept as numbers (kilograms, reps, seconds), so each person
/// sees their own units. No set-by-set log leaves the phone.
class SharedStrength {
  const SharedStrength({
    required this.exercises,
    required this.sets,
    required this.volumeKg,
  });

  final List<SharedExercise> exercises;
  final int sets;
  final double volumeKg;

  static const maxExercises = 20;

  static SharedStrength? of(ActivitySummary s) {
    final w = s.workout;
    if (w == null || s.setsDone == 0) return null;
    final out = <SharedExercise>[];
    for (final e in w.exercises) {
      final sets = e.sets.where((x) => x.counts).toList();
      if (sets.isEmpty) continue;
      var best = sets.first;
      for (final x in sets) {
        final a = x.e1rmKg ?? (x.weightKg ?? 0);
        final b = best.e1rmKg ?? (best.weightKg ?? 0);
        if (a > b ||
            (a == b && (x.reps ?? 0) > (best.reps ?? 0)) ||
            (a == b && (x.durationS ?? 0) > (best.durationS ?? 0))) {
          best = x;
        }
      }
      out.add(
        SharedExercise(
          name: e.name,
          sets: sets.length,
          weightKg: best.weightKg,
          reps: best.reps,
          durationS: best.durationS,
        ),
      );
    }
    if (out.isEmpty) return null;
    return SharedStrength(
      exercises: out.take(maxExercises).toList(),
      sets: s.setsDone,
      volumeKg: s.volumeKg,
    );
  }

  Map<String, Object?> toJson() => {
    'sets': sets,
    'volume_kg': double.parse(volumeKg.toStringAsFixed(1)),
    'exercises': [for (final e in exercises) e.toJson()],
  };

  /// Written by someone else: every value is checked and bounded before it is shown.
  static SharedStrength? fromJson(Object? j) {
    if (j is! Map) return null;
    final list = <SharedExercise>[];
    for (final x in (j['exercises'] as List? ?? const []).take(maxExercises)) {
      final e = SharedExercise.fromJson(x);
      if (e != null) list.add(e);
    }
    final sets = (j['sets'] as num?)?.toInt() ?? 0;
    final vol = (j['volume_kg'] as num?)?.toDouble() ?? 0;
    if (list.isEmpty) return null;
    return SharedStrength(
      exercises: list,
      sets: sets.clamp(0, 9999),
      volumeKg: vol.isFinite ? vol.clamp(0, 1e7).toDouble() : 0,
    );
  }
}

class SharedExercise {
  const SharedExercise({
    required this.name,
    required this.sets,
    this.weightKg,
    this.reps,
    this.durationS,
  });
  final String name;
  final int sets;
  final double? weightKg;
  final int? reps;
  final int? durationS;

  /// "4 sets · best 62.5 kg × 8".
  String line(bool imperial) {
    final best = setText(
      WorkoutSet(weightKg: weightKg, reps: reps, durationS: durationS),
      imperial,
    );
    return '$sets ${sets == 1 ? 'set' : 'sets'}${best.isEmpty ? '' : ' · best $best'}';
  }

  Map<String, Object?> toJson() => {
    'n': name,
    's': sets,
    if (weightKg != null) 'w': double.parse(weightKg!.toStringAsFixed(2)),
    if (reps != null) 'r': reps,
    if (durationS != null) 'd': durationS,
  };

  static SharedExercise? fromJson(Object? j) {
    if (j is! Map) return null;
    final name = safeText(j['n'] as String?, max: 60);
    if (name.isEmpty) return null;
    double? w = (j['w'] as num?)?.toDouble();
    if (w != null && (!w.isFinite || w < 0 || w > 2000)) w = null;
    int? opt(Object? v, int max) {
      final n = (v as num?)?.toInt();
      return n == null || n < 0 || n > max ? null : n;
    }

    return SharedExercise(
      name: name,
      sets: opt(j['s'], 999) ?? 0,
      weightKg: w,
      reps: opt(j['r'], 9999),
      durationS: opt(j['d'], 86400),
    );
  }
}

/// A post that is not an activity: words with up to five photos or videos.
class SharedNote {
  const SharedNote({required this.text, this.media = const [], this.sensitive = false});
  final String text;
  final List<PostMediaItem> media;

  /// The poster marked it sensitive (the photo check warned them): blurred for everyone.
  final bool sensitive;

  Map<String, Object?> toJson() => {
    'v': 1,
    'text': text,
    'media': [for (final m in media) m.toJson()],
    if (sensitive) 'sensitive': true,
  };

  static SharedNote fromJson(Map<String, dynamic> j) => SharedNote(
    sensitive: j['sensitive'] == true,
    text: safeText(j['text'] as String?, max: 4000, multiline: true),
    media: [
      for (final m in (j['media'] as List? ?? const []).take(maxPostMedia))
        ?PostMediaItem.fromJson(m),
    ],
  );
}

/// Why a post could not be shown in full.
enum PostLock {
  /// Opened and its signature checked.
  open,

  /// The key it was locked with has not reached this phone (yet).
  waitingForKey,

  /// The person's keys changed since this phone last saw them; check their safety code first.
  keysChanged,

  /// It did not open or its signature did not check out. Never shown.
  broken,
}

class FeedPost {
  const FeedPost({
    required this.id,
    required this.owner,
    required this.ownerAccountId,
    required this.audience,
    required this.epoch,
    required this.createdMs,
    required this.cheers,
    required this.cheered,
    required this.comments,
    required this.mine,
    required this.lock,
    this.activity,
    this.clubId,
    this.note,
    this.kind = 'activity',
    this.sensitive = false,
  });

  final String id;

  /// Members' reports marked it sensitive (the server's moderation): blurred until tapped, or
  /// left out, as the person chose in Settings.
  final bool sensitive;

  /// 'activity' or 'note' (words with photos).
  final String kind;
  final String owner;
  final String ownerAccountId;
  final Audience audience;
  final int epoch;
  final int createdMs;
  final int cheers;
  final bool cheered;
  final int comments;
  final bool mine;
  final PostLock lock;
  final SharedActivity? activity;

  /// Set for a post of words with photos or a video.
  final SharedNote? note;

  /// Its photos and videos, whichever kind of post it is.
  List<PostMediaItem> get media => activity?.media ?? note?.media ?? const [];

  /// Set for a post shared with a club (audience `club:<id>`).
  final String? clubId;

  /// The key scope that locks this post and its comments.
  String get scope =>
      clubId != null ? 'club/$clubId' : 'followers/$ownerAccountId';

  /// Public posts, and posts in a public club, are not locked.
  bool get plain => epoch == 0;

  FeedPost withCheer(bool on) => FeedPost(
    id: id,
    owner: owner,
    ownerAccountId: ownerAccountId,
    audience: audience,
    epoch: epoch,
    createdMs: createdMs,
    cheers: (cheers + (on == cheered ? 0 : (on ? 1 : -1))).clamp(0, 1 << 30),
    cheered: on,
    comments: comments,
    mine: mine,
    lock: lock,
    activity: activity,
    clubId: clubId,
    note: note,
    kind: kind,
    sensitive: sensitive,
  );

  FeedPost withComments(int n) => FeedPost(
    id: id,
    owner: owner,
    ownerAccountId: ownerAccountId,
    audience: audience,
    epoch: epoch,
    createdMs: createdMs,
    cheers: cheers,
    cheered: cheered,
    comments: n,
    mine: mine,
    lock: lock,
    activity: activity,
    clubId: clubId,
    note: note,
    kind: kind,
    sensitive: sensitive,
  );
}

class PostComment {
  const PostComment({
    required this.id,
    required this.author,
    required this.createdMs,
    required this.text,
    this.replyTo,
    required this.mine,
  });
  final String id;
  final String author;
  final int createdMs;

  /// Null when it could not be opened or checked; the list says so instead of guessing.
  final String? text;

  /// The comment this one answers (one level deep), if any.
  final String? replyTo;
  final bool mine;
}

/// One alert: who did what to which item. The server never knows the words.
/// Your standing with the server's moderation (GET /v1/me/standing).
/// An item kind in a word, for notices and the hidden item's page.
String itemWord(String kind) => switch (kind) {
  'comment' => 'comment',
  'route' => 'route',
  'segment' => 'segment',
  'effort' => 'segment time',
  'challenge' => 'challenge',
  'profile' => 'profile',
  'club' => 'club',
  'event' => 'event',
  'messages' => 'messages',
  _ => 'post',
};

/// The community rule a code stands for, in the words of the report sheet (safety_sheets.dart).
String ruleName(String? code) => switch (code) {
  'spam' => 'Spam or scam',
  'harassment' => 'Harassment or hate',
  'danger' => 'Danger or violence',
  'private' => 'Private information',
  'sexual' => 'Sexual content',
  'child' => "A child's safety",
  'other' => 'Something else against the community rules',
  _ => 'The community rules',
};

/// How an automatic decision was made, in plain words (ADR 0029: nobody looks).
String decidedWords(String? decided, {String what = 'post'}) => switch (decided) {
  'hold' => "Automatically, after a report for a child's safety. It counts nothing against you.",
  'appeal' => "Automatically, on a second look: only long-standing members' reports counted.",
  'notice' => 'Automatically, from a complete legal notice sent through the website.',
  _ =>
    "Automatically, from several members' reports, weighted by how long they have been members and how often their reports held. Nobody looked at your $what to decide.",
};

/// Something of yours hidden by reports in the last 90 days (GET /v1/me/standing, `hidden`).
class HiddenItem {
  const HiddenItem({
    required this.kind,
    required this.id,
    this.rule,
    this.decided,
    required this.hiddenMs,
    required this.strike,
    this.appealUntilMs,
  });
  final String kind;
  final String id;
  final String? rule;
  final String? decided;
  final int hiddenMs;

  /// Whether it gave a warning.
  final bool strike;
  final int? appealUntilMs;
}

class ModStanding {
  const ModStanding({
    required this.status,
    required this.strikes,
    this.hidden = const [],
  });

  /// "good", "followers_only", "one_post_a_day" or "suspended".
  final String status;
  final List<Strike> strikes;
  final List<HiddenItem> hidden;

  static ModStanding fromJson(Map<String, dynamic> j) => ModStanding(
    status: j['standing'] as String? ?? 'good',
    strikes: [
      for (final s in (j['strikes'] as List? ?? const []))
        if (s is Map)
          Strike(
            kind: s['kind'] as String? ?? 'post',
            id: s['id'] as String? ?? '',
            givenMs: (s['given_ms'] as num?)?.toInt() ?? 0,
            endsMs: (s['ends_ms'] as num?)?.toInt() ?? 0,
            appealUntilMs: (s['appeal_until_ms'] as num?)?.toInt(),
            rule: s['rule'] as String?,
            decided: s['decided'] as String?,
          ),
    ],
    hidden: [
      for (final h in (j['hidden'] as List? ?? const []))
        if (h is Map)
          HiddenItem(
            kind: h['kind'] as String? ?? 'post',
            id: h['id'] as String? ?? '',
            rule: h['rule'] as String?,
            decided: h['decided'] as String?,
            hiddenMs: (h['hidden_ms'] as num?)?.toInt() ?? 0,
            strike: h['strike'] == true,
            appealUntilMs: (h['appeal_until_ms'] as num?)?.toInt(),
          ),
    ],
  );
}

/// One warning: for which item, when it was given and stops counting, and until when it may
/// be appealed (null: it was appealed already, or the time has passed).
class Strike {
  const Strike({
    required this.kind,
    required this.id,
    required this.givenMs,
    required this.endsMs,
    this.appealUntilMs,
    this.rule,
    this.decided,
  });
  final String kind;
  final String id;
  final int givenMs;
  final int endsMs;
  final int? appealUntilMs;

  /// The community rule it was for, and how it was decided ([ruleName], [decidedWords]).
  final String? rule;
  final String? decided;
}

class Alert {
  const Alert({
    required this.id,
    required this.kind,
    required this.actor,
    required this.target,
    required this.createdMs,
    required this.read,
    this.rule,
    this.decided,
  });
  final int id;
  final String kind;
  final String? actor;
  final String target;
  final int createdMs;
  final bool read;

  /// On moderation notices: the community rule, and how it was decided.
  final String? rule;
  final String? decided;

  /// A notice about something of yours hidden or cleared, opened on the hidden item's page.
  bool get aboutYourItem => kind.startsWith('moderation') || kind == 'hold_lapsed';

  /// What [target] ("kind:id") is, in a word.
  String get targetWord {
    final i = target.indexOf(':');
    final k = i < 0 ? 'post' : target.substring(0, i);
    return itemWord(k);
  }

  /// The sentence shown, with [what] naming the target when the phone knows it (your own
  /// activity's name).
  String sentence({String? what}) {
    final who = actor ?? 'Someone';
    final item = what ?? 'your activity';
    return switch (kind) {
      'moderation' => 'Your $targetWord was hidden after members reported it: ${ruleName(rule)}',
      'moderation_profile' => 'Your profile photos and bio were cleared after members reported them: ${ruleName(rule)}',
      'moderation_club' => 'Your club was hidden after members reported it: ${ruleName(rule)}',
      'moderation_event' => 'Your event was hidden after members reported it: ${ruleName(rule)}',
      'moderation_messages' => 'You got a warning after several members reported your messages: ${ruleName(rule)}',
      'hold_lapsed' => target.startsWith('profile:')
          ? 'Your profile photos and bio were cleared after a report. You can add new ones or ask for a second look.'
          : 'Your $targetWord was hidden after a report. You can delete it or ask for a second look.',
      'photo_match' => 'A photo in your post looks like one hidden after members reported it, so your post is blurred until people tap to see it. You can change the photo or delete the post.',
      'report_upheld' => 'Your report: it is now hidden. It broke "${ruleName(rule)}". Thank you.',
      'report_no_action' => "Your report: no action this time. Not enough members' reports held it up.",
      'follow' => '$who started following you',
      'follow_request' => '$who asked to follow you',
      'follow_approved' => '$who approved your request',
      'cheer' => '$who cheered $item',
      'comment' => '$who commented on $item',
      'club_request' => '$who asked to join your club',
      'club_join' => '$who joined your club',
      'club_approved' => '$who let you into the club',
      'club_invite' => '$who invited you to a club',
      'conversation' => '$who sent you a message',
      'rsvp' => '$who answered your event',
      _ => '$who did something new',
    };
  }
}

/// A conversation: direct (one other person) or a group.
class Chat {
  const Chat({
    required this.id,
    required this.members,
    required this.lastSeq,
    required this.lastMs,
    required this.unread,
    this.muted = false,
    this.clearedSeq = 0,
  });
  final String id;

  /// Everyone in it, you included.
  final List<String> members;
  final int lastSeq;
  final int lastMs;
  final int unread;
  final bool muted;

  /// You deleted the chat up to this message; nothing before it is shown again.
  final int clearedSeq;

  /// Deleted, and nobody has written since: left out of your list until someone does.
  bool get hidden => clearedSeq > 0 && lastSeq <= clearedSeq;

  /// The others, for the title.
  List<String> others(String me) => [
    for (final m in members)
      if (m != me) m,
  ];

  String title(String me) {
    final o = others(me);
    if (o.isEmpty) return 'Only you';
    if (o.length <= 3) return o.join(', ');
    return '${o.take(2).join(', ')} and ${o.length - 2} others';
  }

  String get scope => 'conversation/$id';
}

class ChatMessage {
  const ChatMessage({
    required this.seq,
    required this.id,
    required this.sender,
    required this.createdMs,
    required this.text,
    required this.mine,
  });
  final int seq;
  final String id;
  final String sender;
  final int createdMs;

  /// Null when it could not be opened or its signature did not check out.
  final String? text;
  final bool mine;
}

class SocialException implements Exception {
  const SocialException(this.message, {this.offline = false});
  final String message;

  /// True when the phone could not reach the server at all (no connection, not a refusal).
  final bool offline;
  @override
  String toString() => message;
}

/// One page of posts. [older] is where the next page of older ones starts (pass it as
/// `before`); null when there are no more.
class PostBatch {
  const PostBatch(this.posts, {this.older});
  final List<FeedPost> posts;
  final int? older;
}

/// The part of a Feed made from several sources that is complete. Each source answers one page
/// of its own; its entry in [nexts] is where its older posts start (null: it has none). Nothing
/// older than the highest of those is complete yet, so it is held back and comes with the next
/// page: "show older" asks from the oldest post shown, and would otherwise jump over a busier
/// person's posts for good.
List<Map<String, dynamic>> completeFeed(
  List<Map<String, dynamic>> rows,
  Iterable<int?> nexts,
) {
  final known = nexts.nonNulls;
  if (known.isEmpty) return rows;
  final floor = known.reduce((a, b) => a > b ? a : b);
  return [
    for (final r in rows)
      if (((r['created_ms'] as num?) ?? 0) >= floor) r,
  ];
}

/// Sharing, the Feed, cheers, comments and alerts (social plan). Posts and comments are locked
/// and signed on the phone; the server stores what it cannot read.
abstract class SocialService extends ChangeNotifier {
  /// False without a server or while signed out: the social parts stay hidden.
  bool get available;

  /// The feed pass to send when fetching the photo or video [mediaId], when it belongs to a
  /// followers-only post of someone you follow (the server keeps no follow list for private
  /// follows, so the pass is what lets it hand the photo over). Null otherwise.
  Future<String?> mediaPass(String mediaId) async => null;

  /// Who can see each of your activities on this phone (activity id to audience); missing
  /// means Only you.
  Audience audienceOf(String activityId);

  /// Shares [item] with [audience], or stops sharing it ([Audience.onlyYou]). A first share is
  /// sent under [postId] when given (the waiting post's own id), so trying again after the reply
  /// was lost updates that post instead of making a second one. Once shared, every later share
  /// of [item] updates the same post.
  Future<void> share(LogItem item, Audience audience, {String? postId});

  /// Your post [postId] is of your activity [activityId] (shared from another phone, which
  /// keeps the link): noted here too, so it shows once in the Feed and a change made on this
  /// phone updates that post rather than making a second one.
  Future<void> adopt(String activityId, String postId, Audience audience) async {}

  /// Your activity [from] was replaced by [to] (split or joined): its post, if it has one, now
  /// belongs to [to]. Whether there was one to move.
  Future<bool> moveShare(String from, String to) async => false;

  /// Takes down the post shared from your activity [activityId], if there is one, so it leaves
  /// your followers' feeds. Called before the activity itself is deleted.
  Future<void> withdraw(String activityId);

  /// Sends a post of words with photos or a video. Photos and videos are sent first, the post
  /// last. [onSent] is told about each item as it arrives, so a retry does not send it again.
  Future<void> publishNote(
    String postId,
    String text,
    List<LocalMedia> media,
    Audience audience, {
    void Function(int sent, int total)? progress,
    void Function(List<LocalMedia> media)? onSent,
    bool sensitive = false,
  }) => throw const SocialException('Sign in to post.');

  /// Activities whose next share goes out marked sensitive (the poster chose so after the
  /// photo check warned them); the post queue sets it before sharing.
  final sensitiveShares = <String>{};

  /// Reports [kind] [id] with a [reason] (its name; the server keeps only [code] and weighs it
  /// automatically, ADR 0029). What the item says is never sent: nobody would read it.
  Future<void> report(
    String kind,
    String id,
    String reason, {
    String? code,
    bool? check,
  }) => throw const SocialException('Sign in to report.');

  /// Your warnings from the server's moderation, and what they mean now (null: none to show,
  /// or a server without moderation).
  Future<ModStanding?> standing() async => null;

  /// People you cannot message, nor they you, because you reported a message of theirs
  /// (server/src/moderation.rs, message stops). Only you can lift one.
  Future<List<String>> messageStops() async => const [];
  Future<void> liftMessageStop(String username) async {}

  /// Asks for a second look at a hidden post or comment ([kind] "post" or "comment"): the
  /// answer is "restored", "kept" or "waiting" (the server's owner decides).
  Future<String> appeal(String kind, String id) =>
      throw const SocialException('Sign in to appeal.');

  /// Deletes a post of yours by its id (one the phone has no copy of, such as a hidden one).
  Future<void> deletePostId(String id) =>
      throw const SocialException('Sign in to post.');

  /// Deletes a post of yours (and its photos and videos).
  Future<void> deletePost(FeedPost post) =>
      throw const SocialException('Sign in to post.');

  /// Sending progress of [share] for an activity with photos or video, as (sent, total) bytes.
  ValueListenable<(int, int)?> get sharing => _noSharing;
  static final _noSharing = ValueNotifier<(int, int)?>(null);

  /// The Feed: yours and everyone you follow, newest first. [before] continues.
  Future<PostBatch> feed({int? before});

  /// What [username] shared that you may see, newest first. [before] continues.
  Future<PostBatch> postsOf(String username, {int? before});

  /// The post shared from your activity [activityId], or null.
  String? postOf(String activityId);

  /// Your activity for a post of yours, or null.
  String? activityOf(String postId);

  Future<FeedPost> cheer(FeedPost post, bool on);

  /// Who cheered a post (usernames, oldest first), leaving out anyone blocked either way. The
  /// server already keeps this list; it was never shown until the Cheers sheet.
  Future<List<String>> cheerers(FeedPost post);
  Future<List<PostComment>> comments(FeedPost post);
  Future<PostComment> comment(FeedPost post, String text, {String? replyTo});
  Future<void> deleteComment(FeedPost post, PostComment c);

  Future<List<Alert>> alerts();
  int get unreadAlerts;
  Future<void> markAlertsRead();

  /// Your conversations, most recent first.
  Future<List<Chat>> chats();

  /// Unread messages across all conversations, as of the last [chats].
  int get unreadMessages;

  /// Starts a conversation with people you follow or who follow you. Their keys must check
  /// out; anyone whose keys do not is named in the error.
  Future<Chat> startChat(List<String> usernames);

  /// Deletes [chat] for you, on all your devices: its messages so far are gone from your
  /// history and it leaves your list until someone writes again. The others keep theirs, and
  /// you stay in it, so a new message still reaches you.
  Future<void> deleteChat(Chat chat);

  /// Messages after [after] (a place in the conversation), oldest first.
  Future<List<ChatMessage>> messages(Chat chat, {int after = 0});

  /// The newest message in [chat], opened and checked on this phone (the server only ever holds
  /// it locked), for the preview in the Messages list. Null when there are none.
  Future<ChatMessage?> lastMessage(Chat chat) async {
    if (chat.lastSeq <= 0) return null;
    final list = await messages(chat, after: chat.lastSeq - 1);
    return list.isEmpty ? null : list.last;
  }

  Future<ChatMessage> send(Chat chat, String text);
  Future<void> markChatRead(Chat chat, int seq);
}

class NoSocialService extends SocialService {
  @override
  bool get available => false;
  @override
  Audience audienceOf(String activityId) => Audience.onlyYou;
  @override
  String? postOf(String activityId) => null;
  @override
  String? activityOf(String postId) => null;
  @override
  int get unreadAlerts => 0;

  static Never _no() => throw const SocialException('Sign in to share.');

  @override
  Future<void> share(LogItem item, Audience audience, {String? postId}) async {
    if (audience != Audience.onlyYou) _no();
  }

  @override
  Future<void> withdraw(String activityId) async {}

  @override
  Future<PostBatch> feed({int? before}) async => const PostBatch([]);
  @override
  Future<PostBatch> postsOf(String username, {int? before}) async =>
      const PostBatch([]);
  @override
  Future<FeedPost> cheer(FeedPost post, bool on) => _no();
  @override
  Future<List<String>> cheerers(FeedPost post) async => const [];
  @override
  Future<List<PostComment>> comments(FeedPost post) async => const [];
  @override
  Future<PostComment> comment(FeedPost post, String text, {String? replyTo}) =>
      _no();
  @override
  Future<void> deleteComment(FeedPost post, PostComment c) => _no();
  @override
  Future<List<Alert>> alerts() async => const [];
  @override
  Future<void> markAlertsRead() async {}
  @override
  Future<List<Chat>> chats() async => const [];
  @override
  int get unreadMessages => 0;
  @override
  Future<Chat> startChat(List<String> usernames) => _no();
  @override
  Future<void> deleteChat(Chat chat) => _no();
  @override
  Future<List<ChatMessage>> messages(Chat chat, {int after = 0}) async =>
      const [];
  @override
  Future<ChatMessage> send(Chat chat, String text) => _no();
  @override
  Future<void> markChatRead(Chat chat, int seq) async {}
}

/// A new item id: 32 lower-case hex characters from the system's secure random source.
String newItemId([Random? random]) {
  final r = random ?? Random.secure();
  return List.generate(
    16,
    (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

class ServerSocialService extends SocialService {
  ServerSocialService(
    this._backend,
    this._net,
    this._account,
    this._profile,
    this._server, {
    MediaHttp? media,
    MediaNative? mediaNative,
  }) : _media = media, // ignore: prefer_initializing_formals
       _mediaNative = mediaNative, // ignore: prefer_initializing_formals
       _lastSession = _account.session?.accountId {
    _account.addListener(_sessionChanged);
  }

  final MediaHttp? _media;
  final MediaNative? _mediaNative;

  /// Photos, videos and Route and map choices of your activities, and your privacy zones. Set
  /// by AppDeps once both exist.
  ExtrasStore? extras;
  PrivacyStore? privacy;

  /// Whether heart rate may go into an activity shared with everyone (Settings, set by
  /// AppDeps). Until the member says yes it is left out.
  bool Function() heartRatePublic = () => false;

  final _sharing = ValueNotifier<(int, int)?>(null);
  @override
  ValueListenable<(int, int)?> get sharing => _sharing;

  final Backend _backend;
  final AccountTransport _net;
  final AccountService _account;
  final ProfileService _profile;
  final String _server;

  /// Activity id to "post id audience", saved on the phone per server and account.
  final _shared = <String, (String, Audience)>{};
  String? _loadedFor;
  int _unread = 0;
  String? _lastSession;

  @override
  bool get available => _account.session != null;
  @override
  int get unreadAlerts => _unread;

  void _sessionChanged() {
    final now = _account.session?.accountId;
    if (now == _lastSession) return;
    _lastSession = now;
    _shared.clear();
    _loadedFor = null;
    _unread = 0;
    _unreadMessages = 0;
    notifyListeners();
  }

  AccountSession get _s {
    final s = _account.session;
    if (s == null) throw const SocialException('Sign in to share.');
    return s;
  }

  String get _prefix => 'shared:$_server:${_s.accountId}:';

  Future<void> _loadShared() async {
    final who = _account.session?.accountId;
    if (who == null || _loadedFor == who) return;
    try {
      final prefs = await _backend.prefsGet();
      _shared.clear();
      for (final e in prefs.entries) {
        if (!e.key.startsWith(_prefix) || e.value.isEmpty) continue;
        final parts = e.value.split(' ');
        if (parts.length != 2) continue;
        _shared[e.key.substring(_prefix.length)] = (
          parts[0],
          Audience.fromWire(parts[1]),
        );
      }
      _loadedFor = who;
    } on BackendError catch (e) {
      AppLog.add('shared posts', e);
    }
  }

  @override
  Audience audienceOf(String activityId) =>
      _shared[activityId]?.$2 ?? Audience.onlyYou;
  @override
  String? postOf(String activityId) => _shared[activityId]?.$1;
  @override
  String? activityOf(String postId) {
    for (final e in _shared.entries) {
      if (e.value.$1 == postId) return e.key;
    }
    return null;
  }

  // ---- calling the server ----

  Future<ServerReply> _call(
    String method,
    String path, {
    Map<String, Object?>? body,
    Map<String, String>? headers,
    bool again = false,
  }) async {
    final s = _s;
    final ServerReply r;
    try {
      r = await _net.send(
        method,
        path,
        body: body,
        token: s.token,
        headers: headers,
      );
    } on AccountException catch (e) {
      throw SocialException(
        e.message,
        offline: e.problem == AccountProblem.offline,
      );
    }
    if (r.status == 401) {
      // Renewed quietly with the device key: asked once more with the new sign-in.
      if (!again && await _account.endExpiredSession(failedToken: s.token)) {
        return _call(method, path, body: body, headers: headers, again: true);
      }
      throw const SocialException('You were signed out. Sign in again.');
    }
    if (r.status == 429) {
      final wait = r.retryAfterS;
      throw SocialException(
        wait == null
            ? 'Too many tries. Wait a moment and try again.'
            : 'Too many tries. Try again in $wait seconds.',
      );
    }
    if (r.kept) throw const SocialException(stillCopying);
    return r;
  }

  SocialException _failed(ServerReply r, String what) => SocialException(
    r.status == 404
        ? 'That $what is no longer there.'
        : r.status == 403
        ? 'You cannot do that with this $what.'
        : r.status == 507
        ? 'The server has no room for this: you may have reached its limit. Remove something and try again.'
        : 'The server could not do that (${r.status}). Try again later.',
  );

  Future<Map<String, dynamic>> _ok(
    String method,
    String path,
    String what, {
    Map<String, String>? headers,
  }) async {
    final r = await _call(method, path, headers: headers);
    if (r.status != 200) throw _failed(r, what);
    return r.body;
  }

  Future<Map<String, dynamic>> _step(
    String method,
    Map<String, Object?> args,
  ) async {
    await _identityReady();
    try {
      return await _backend.accountStep(method, args);
    } on BackendError catch (e) {
      throw SocialException(_stepMessage(e.detail));
    }
  }

  // ---- versions and signed deletions (plan-d2.md, D2.3) ----

  /// A version for an item about to be written, and its stamp: the time now in milliseconds, past
  /// [after] (a version the server already has). Empty when the identity keys cannot sign now;
  /// the server takes that only for an item that has no version yet.
  Future<Map<String, Object?>> _versionOf(
    Map<String, Object?> item, {
    String parent = '',
    int after = 0,
  }) async {
    // Kept well below the largest int, so a version set far ahead can never overflow here.
    final v = max(DateTime.now().millisecondsSinceEpoch, min(after, 1 << 62) + 1);
    try {
      final s = await _step('account_stamp', {
        'item': item,
        'version': v,
        'parent': parent,
      });
      return {'version': v, 'stamp': s['stamp']};
    } on SocialException catch (e) {
      AppLog.add('version stamp', e);
      return {};
    }
  }

  /// A signed deletion of an item, the body of its DELETE; null when it cannot be signed now.
  Future<Map<String, Object?>?> _deletionOf(
    String kind,
    String id, {
    String parent = '',
    int after = 0,
  }) async {
    // Kept well below the largest int, so a version set far ahead can never overflow here.
    final v = max(DateTime.now().millisecondsSinceEpoch, min(after, 1 << 62) + 1);
    try {
      final s = await _step('account_sign_deletion', {
        'kind': kind,
        'id': id,
        'parent': parent,
        'version': v,
      });
      return {'version': v, 'signature': s['signature']};
    } on SocialException catch (e) {
      AppLog.add('signed deletion', e);
      return null;
    }
  }

  /// The version the server has for an item, or 0.
  Future<int> _serverVersion(String kind, String id) async {
    final r = await _call('GET', '/v1/versions/$kind/$id');
    final v = r.body['version'];
    return r.status == 200 && v is num ? v.toInt() : 0;
  }

  /// Writes [body] with a version stamp over [item] (the fields of its own signature). When the
  /// server has a newer version (a phone whose clock is behind), once more past that one.
  Future<ServerReply> _versionedWrite(
    String method,
    String path,
    Map<String, Object?> body,
    Map<String, Object?> item, {
    required String kind,
    required String id,
    String parent = '',
    Map<String, String>? headers,
  }) async {
    var r = await _call(
      method,
      path,
      body: {...body, ...await _versionOf(item, parent: parent)},
      headers: headers,
    );
    if (r.status == 409) {
      final have = await _serverVersion(kind, id);
      if (have > 0) {
        r = await _call(
          method,
          path,
          body: {
            ...body,
            ...await _versionOf(item, parent: parent, after: have),
          },
          headers: headers,
        );
      }
    }
    return r;
  }

  /// Deletes with a signed deletion, the same way.
  Future<ServerReply> _versionedDelete(
    String path, {
    required String kind,
    required String id,
    String parent = '',
    Map<String, String>? headers,
  }) async {
    var r = await _call(
      'DELETE',
      path,
      body: await _deletionOf(kind, id, parent: parent),
      headers: headers,
    );
    if (r.status == 409) {
      final have = await _serverVersion(kind, id);
      if (have > 0) {
        r = await _call(
          'DELETE',
          path,
          body: await _deletionOf(kind, id, parent: parent, after: have),
          headers: headers,
        );
      }
    }
    return r;
  }

  /// Opens your identity keys first if this phone has not yet (see ProfileService.ensureIdentity).
  Future<void> _identityReady() async {
    try {
      await _profile.ensureIdentity();
    } on ProfileException catch (e) {
      AppLog.add('identity keys', e);
    }
  }

  static String _stepMessage(String code) => switch (code) {
    'no_identity' => 'Your keys are not open on this phone yet. Open your account in You, then try again.',
    'no_group_key' => 'The key for this is not on this phone yet.',
    _ => 'Waypoint could not lock or open this. Try again in a moment.',
  };

  // ---- keys ----

  /// Makes sure this phone holds [owner]'s follower key for [epoch], and says why not when it
  /// cannot (not sent to you yet, or the owner's keys are not trusted).
  Future<PostLock> _ensureKey(
    String owner,
    String ownerAccountId,
    int epoch,
  ) async {
    final scope = 'followers/$ownerAccountId';
    final has = await _step('account_group_has', {
      'scope': scope,
      'epoch': epoch,
    });
    if (has['has'] == true) return PostLock.open;
    final keys = await _keysOf(owner);
    if (keys == null) return PostLock.waitingForKey;
    if (!keys.trusted || keys.accountId != ownerAccountId) return PostLock.keysChanged;
    // Follows the server cannot see: the key comes from your mailbox.
    final pf = _profile.follows;
    if (pf != null) {
      try {
        await _identityReady();
        // Only this owner's mailbox, without sign-in.
        await pf.collect(_s, only: ownerAccountId);
      } on Object catch (e) {
        AppLog.add('collect follower keys', e);
      }
      final again = await _step('account_group_has', {'scope': scope, 'epoch': epoch});
      if (again['has'] == true) return PostLock.open;
      // Someone followed the new way: their key comes only through the mailbox, so the old
      // signed-in key lookup (which would name you) is skipped.
      final e = await pf.entryOf(FollowDirection.following, ownerAccountId);
      if (e != null && e.mailbox.isNotEmpty) return PostLock.waitingForKey;
    }
    final r = await _call(
      'GET',
      '/v1/people/${Uri.encodeComponent(owner)}/audience-keys',
    );
    if (r.status == 404) return PostLock.waitingForKey;
    if (r.status != 200) throw _failed(r, 'key');
    final list = (r.body['keys'] as List? ?? const [])
        .cast<Map<String, dynamic>>();
    final env = list
        .where((k) => (k['epoch'] as num?)?.toInt() == epoch)
        .firstOrNull;
    if (env == null) return PostLock.waitingForKey;
    try {
      await _identityReady();
      await _backend.accountStep('account_group_open', {
        'scope': scope,
        'epoch': epoch,
        'account_id': _s.accountId,
        'sender_account_id': ownerAccountId,
        'sender_public': keys.public,
        'envelope': env['envelope'],
      });
    } on BackendError catch (e) {
      AppLog.add('open follower key', e);
      return PostLock.broken;
    }
    return PostLock.open;
  }

  /// Whether the club of [scope] (`club/<id>`) lists [username] as its owner or an admin.
  Future<bool> _isClubAdmin(String scope, String username) async {
    final id = scope.substring('club/'.length);
    final r = await _call('GET', '/v1/clubs/$id/members?status=active');
    if (r.status != 200) return false;
    return (r.body['members'] as List? ?? const [])
        .cast<Map<String, dynamic>>()
        .any((m) => m['username'] == username && ClubRole.of(m['role'] as String?) != ClubRole.member);
  }

  Future<bool> _openClubEnvelope(
    String scope,
    int epoch,
    Map<String, dynamic> env,
  ) async {
    final by = env['sealed_by'] as String?;
    final byId = env['sealed_by_account_id'] as String?;
    if (by == null || byId == null) return false;
    final keys = await _keysOf(by);
    if (keys == null || !keys.trusted || keys.accountId != byId) return false;
    // Only the club's admins hand out its key (your own, from another of your phones, too):
    // a key from anyone else is never used (review 2026-12-01, core 3).
    if (by != _s.username && !await _isClubAdmin(scope, by)) {
      AppLog.add('open club key', 'sealed by someone who is not an admin of the club');
      return false;
    }
    try {
      await _identityReady();
      await _backend.accountStep('account_group_open', {
        'scope': scope,
        'epoch': epoch,
        'account_id': _s.accountId,
        'sender_account_id': byId,
        'sender_public': keys.public,
        'envelope': env['envelope'],
      });
      return true;
    } on BackendError catch (e) {
      AppLog.add('open club key', e);
      return false;
    }
  }

  /// Whether this phone holds the club's key for [epoch], fetching it when it does not.
  Future<bool> _clubKey(String clubId, int epoch) async {
    final has = await _step('account_group_has', {
      'scope': 'club/$clubId',
      'epoch': epoch,
    });
    if (has['has'] == true) return true;
    final b = await _ok('GET', '/v1/clubs/$clubId/keys', 'club');
    final env = (b['keys'] as List? ?? const [])
        .cast<Map<String, dynamic>>()
        .where((k) => (k['epoch'] as num?)?.toInt() == epoch)
        .firstOrNull;
    if (env == null) return false;
    return _openClubEnvelope('club/$clubId', epoch, env);
  }

  /// Makes sure this phone holds the key that locks [post] (the owner's follower key or the
  /// club's key).
  Future<PostLock> _keyFor(FeedPost post) async {
    final club = post.clubId;
    if (club == null) {
      return _ensureKey(post.owner, post.ownerAccountId, post.epoch);
    }
    return await _clubKey(club, post.epoch)
        ? PostLock.open
        : PostLock.waitingForKey;
  }

  Future<PersonKeys?> _keysOf(String username) async {
    try {
      return await _profile.keysOf(username);
    } on ProfileException catch (e) {
      throw SocialException(e.message);
    }
  }

  Future<bool> _verify(String author, Map<String, Object?> fields) async {
    final keys = await _keysOf(author);
    if (keys == null || !keys.trusted) return false;
    final r = await _step('account_verify', {...fields, 'public': keys.public});
    return r['ok'] == true;
  }

  /// Your current follower key epoch, making the first one if there is none yet.
  Future<int> _myEpoch() async {
    var status = await _ok('GET', '/v1/audience', 'audience');
    var epoch = (status['epoch'] as num?)?.toInt() ?? 0;
    if (epoch == 0 || status['needs_rotation'] == true) {
      try {
        await _profile.syncFollowerKeys();
      } on ProfileException catch (e) {
        throw SocialException(e.message);
      }
      status = await _ok('GET', '/v1/audience', 'audience');
      epoch = (status['epoch'] as num?)?.toInt() ?? 0;
    }
    if (epoch == 0) {
      throw const SocialException(
        'Your follower key is not ready. Open your profile in You, then try again.',
      );
    }
    final lock = await _ensureKey(_s.username, _s.accountId, epoch);
    if (lock != PostLock.open) {
      throw const SocialException('Your own follower key could not be opened.');
    }
    return epoch;
  }

  // ---- sharing ----

  @override
  Future<void> withdraw(String activityId) async {
    await _loadShared();
    final before = _shared[activityId];
    if (before == null) return;
    final r = await _versionedDelete(
      '/v1/posts/${before.$1}',
      kind: 'post',
      id: before.$1,
    );
    if (r.status != 204 && r.status != 200 && r.status != 404) {
      throw _failed(r, 'post');
    }
    await _remember(activityId, null);
    notifyListeners();
  }

  @override
  Future<void> adopt(String activityId, String postId, Audience audience) async {
    await _loadShared();
    if (_shared.containsKey(activityId) || activityOf(postId) != null) return;
    await _remember(activityId, (postId, audience));
  }

  @override
  Future<bool> moveShare(String from, String to) async {
    await _loadShared();
    final v = _shared[from];
    if (v == null || _shared.containsKey(to)) return false;
    await _remember(from, null);
    await _remember(to, v);
    return true;
  }

  @override
  Future<void> share(LogItem item, Audience audience, {String? postId}) async {
    await _loadShared();
    final before = _shared[item.id];
    if (audience == Audience.onlyYou) {
      if (before == null) return;
      final r = await _versionedDelete(
        '/v1/posts/${before.$1}',
        kind: 'post',
        id: before.$1,
      );
      if (r.status != 204 && r.status != 200 && r.status != 404) {
        throw _failed(r, 'post');
      }
      await _remember(item.id, null);
      final store = extras;
      if (store != null) {
        final x = store.of(item.id);
        await store.put(
          item.id,
          x.copyWith(
            media: [for (final m in x.media) m.withSent(null)],
            maps: [for (final m in x.maps) m.withSent(null)],
            publicMaps: [for (final m in x.publicMaps) m.withSent(null)],
          ),
        );
      }
      return;
    }
    final id = before?.$1 ?? postId ?? newItemId();
    final shared = await _shareBody(
      item,
      id,
      public: audience == Audience.anyone,
    );
    final json = shared.toJson();
    // Heart rate is health information: in a public activity only when the member said yes.
    if (audience == Audience.anyone && !heartRatePublic()) {
      json['avg_hr'] = null;
      json['max_hr'] = null;
    }
    // Marked sensitive by its poster: this share (the post queue) or an earlier one, kept with
    // the activity on this phone, so a later re-share keeps the mark.
    if (sensitiveShares.contains(item.id) ||
        (extras?.of(item.id).sensitive ?? false)) {
      json['sensitive'] = true;
    }
    final plain = utf8.encode(jsonEncode(json));
    final int epoch;
    final String body;
    if (audience == Audience.anyone) {
      epoch = 0;
      body = base64Encode(plain);
    } else {
      epoch = await _myEpoch();
      final sealed = await _step('account_content_seal', {
        'scope': 'followers/${_s.accountId}',
        'epoch': epoch,
        'item': id,
        'body': base64Encode(plain),
      });
      body = sealed['sealed'] as String;
    }
    final fields = {
      'kind': 'post',
      'id': id,
      'post_kind': 'activity',
      'audience': audience.wire,
      'epoch': epoch,
      'body': body,
    };
    final sig = await _step('account_sign', fields);
    final r = await _versionedWrite(
      'PUT',
      '/v1/posts/$id',
      {
        'kind': 'activity',
        'audience': audience.wire,
        'epoch': epoch,
        'body': body,
        'signature': sig['signature'],
      },
      fields,
      kind: 'post',
      id: id,
    );
    if (r.status != 200 && r.status != 201 && r.status != 204) {
      throw _failed(r, 'post');
    }
    await _remember(item.id, (id, audience));
  }

  /// What a post of [item] says: its numbers and words, the route with your privacy zones and
  /// route choice applied, and its photos, videos and map pictures, sealed and sent under the
  /// post [id]. Used for your followers and for clubs alike. With [own] (a club's post), the
  /// pictures are sent again for this post and the phone does not note them as sent, since
  /// what was sent belongs to the followers' post.
  /// [public]: a post anyone can read (for Anyone, or an open club): its ends are always
  /// hidden, at the public size, even with the hide distance Off (review M5).
  Future<SharedActivity> _shareBody(
    LogItem item,
    String id, {
    bool own = false,
    bool public = false,
  }) async {
    final store = own ? null : extras;
    await extras?.load();
    // Nothing goes before the places are known and up to date, and this activity's circles are
    // made and backed up (fail closed; ADR 0032, point 12; independent review 2026-11-25, A5).
    final track = item.summary.track;
    final p = privacy;
    PlaceCircles? hide;
    // Without the privacy store there is no way to hide the start and end: a route is never sent
    // then (fail closed; ADR 0031 second review #9). The app always wires one in (deps.dart).
    if (p == null && track.length > 1) {
      throw const SocialException(
        'Your privacy zones could not be read, so nothing was shared. Try again in a moment.',
      );
    }
    if (p != null) {
      // The circles as they are after the backup run (review M1), every change backed up.
      hide = await p.circlesToShare(
        item.id,
        track,
        use: public ? 'public' : 'app',
        minM: public ? SharedActivity.hiddenEnds : null,
      );
      if (hide == null) throw SocialException(p.sharePaused('nothing was shared'));
    }
    var x = extras?.of(item.id) ?? const ActivityExtras();
    if (own) {
      LocalMedia fresh(LocalMedia m) => LocalMedia(
        path: m.path,
        kind: m.kind,
        width: m.width,
        height: m.height,
        durationMs: m.durationMs,
        posterPath: m.posterPath,
      );
      x = x.copyWith(
        media: [for (final m in x.media) fresh(m)],
        maps: [for (final m in x.maps) fresh(m)],
        publicMaps: [for (final m in x.publicMaps) fresh(m)],
      );
    }
    // A post anyone can read carries the pictures drawn with its larger circles (ADR 0032
    // follow-up). Either way, a map picture drawn with other circles than this post uses now
    // may show what they hide: it is not sent (second review of ADR 0031, #3).
    final drawnFor = public ? x.publicMapsStamp : x.mapsStamp;
    var pictures = public ? x.publicMaps : x.maps;
    if (pictures.isNotEmpty && hide != null && drawnFor != hide.stamp) {
      AppLog.add('share', 'map pictures drawn with older privacy settings were left out');
      pictures = const [];
    }
    final route = hide == null
        ? null
        : privateRoute(track, circles: hide, maxPoints: SharedActivity.maxPoints);
    var shared = SharedActivity.of(
      item.summary,
      id: item.id,
      route: route,
      show: x.show,
      text: x.text,
    );
    final items = <PostMediaItem>[], maps = <PostMediaItem>[];
    if (x.media.isNotEmpty ||
        (x.show.kind == RouteShowKind.map && pictures.isNotEmpty)) {
      final wanted = [
        ...x.media,
        if (x.show.kind == RouteShowKind.map) ...pictures,
      ];
      final sent = await _sendAll(
        id,
        wanted,
        progress: (a, b) => _sharing.value = (a, b),
        onSent: (done) async {
          final drawn = done.skip(x.media.length).toList();
          x = x.copyWith(
            media: done.take(x.media.length).toList(),
            maps: public ? null : drawn,
            publicMaps: public ? drawn : null,
          );
          await store?.put(item.id, x);
        },
      );
      _sharing.value = null;
      items.addAll(sent.take(x.media.length));
      final drawn = sent.skip(x.media.length).toList();
      for (var i = 0; i < drawn.length; i++) {
        final m = drawn[i];
        maps.add(
          PostMediaItem(
            id: m.id,
            key: m.key,
            kind: MediaKind.map,
            width: m.width,
            height: m.height,
            dark: i == 1,
          ),
        );
      }
      shared = shared.withMedia(items, maps);
    }
    return shared;
  }

  /// Seals and sends each item not yet sent (a video's still too), in order. Returns what the
  /// post describes. [onSent] gets the list with what has arrived marked, after each item.
  Future<List<PostMediaItem>> _sendAll(
    String postId,
    List<LocalMedia> items, {
    void Function(int sent, int total)? progress,
    Future<void> Function(List<LocalMedia> done)? onSent,
  }) async {
    final http = _media, native = _mediaNative;
    if (http == null || native == null) {
      throw const SocialException(
        'Photos and videos need this phone\'s media support.',
      );
    }
    final dir = (await native.dirs()).cache;
    // What is left to send, for the progress bar.
    var total = 0, done = 0;
    for (final m in items) {
      if (m.sent == null) total += await _size(m.path);
      if (m.kind == MediaKind.video &&
          m.sentPoster == null &&
          m.posterPath != null) {
        total += await _size(m.posterPath!);
      }
    }
    final now = [...items];
    final out = <PostMediaItem>[];
    for (var i = 0; i < now.length; i++) {
      var m = now[i];
      PostMediaItem? poster = m.sentPoster;
      if (m.kind == MediaKind.video && poster == null && m.posterPath != null) {
        poster = await _sendOne(
          dir,
          postId,
          m.posterPath!,
          MediaKind.poster,
          m.width,
          m.height,
          progress: (a, _) => progress?.call(done + a, total),
        );
        done += await _size(m.posterPath!);
        m = m.withSent(m.sent, poster: poster);
      }
      var item = m.sent;
      if (item == null) {
        final size = await _size(m.path);
        item = await _sendOne(
          dir,
          postId,
          m.path,
          m.kind,
          m.width,
          m.height,
          ms: m.durationMs,
          poster: poster,
          progress: (a, _) => progress?.call(done + a, total),
        );
        done += size;
        m = m.withSent(item, poster: poster);
      }
      now[i] = m;
      out.add(item);
      await onSent?.call(now);
    }
    return out;
  }

  static Future<int> _size(String path) async {
    try {
      return await File(path).length();
    } on FileSystemException {
      throw const SocialException(
        'A photo or video for this post is no longer on this phone. Remove it and add it again.',
      );
    }
  }

  Future<PostMediaItem> _sendOne(
    String dir,
    String postId,
    String path,
    MediaKind kind,
    int w,
    int h, {
    int ms = 0,
    PostMediaItem? poster,
    void Function(int sent, int total)? progress,
  }) async {
    final id = newItemId();
    final sealed = '$dir/up-$id';
    try {
      final r = await _backend.accountStep('account_media_seal', {
        'item': id,
        'in': path,
        'out': sealed,
      });
      final int st;
      try {
        st = await _media!.upload(
          sealed,
          id,
          postId,
          _s.token,
          progress: progress,
        );
      } on IOException {
        throw const SocialException(
          'No connection. It sends by itself when you are back online.',
          offline: true,
        );
      } on TimeoutException {
        throw const SocialException(
          'The connection is too slow right now. It will try again.',
        );
      }
      if (st == 401) {
        if (await _account.endExpiredSession(failedToken: _s.token)) {
          throw const SocialException('Your sign-in was renewed. It sends again by itself.');
        }
        throw const SocialException('You were signed out. Sign in again.');
      }
      if (st == 507) {
        throw const SocialException(
          'Your space for photos and videos on the server is full. Delete older posts with videos to make room.',
        );
      }
      if (st == 413) {
        throw const SocialException('That video is too large to send.');
      }
      if (st != 204 && st != 200) {
        throw SocialException(
          'A photo or video could not be sent ($st). It will try again.',
        );
      }
      return PostMediaItem(
        id: id,
        key: r['key'] as String,
        kind: kind,
        width: w,
        height: h,
        durationMs: ms,
        poster: poster,
      );
    } on BackendError catch (e) {
      throw SocialException(
        'A photo or video could not be locked for sending: ${e.message}',
      );
    } finally {
      try {
        await File(sealed).delete();
      } on FileSystemException {
        // Never written.
      }
    }
  }

  /// Seals (unless public), signs and stores a post of [kind] with [body].
  Future<void> _putPost(
    String id,
    String kind,
    Audience audience,
    Map<String, Object?> body,
  ) async {
    final plain = utf8.encode(jsonEncode(body));
    final int epoch;
    final String sealedBody;
    if (audience == Audience.anyone) {
      epoch = 0;
      sealedBody = base64Encode(plain);
    } else {
      epoch = await _myEpoch();
      final sealed = await _step('account_content_seal', {
        'scope': 'followers/${_s.accountId}',
        'epoch': epoch,
        'item': id,
        'body': base64Encode(plain),
      });
      sealedBody = sealed['sealed'] as String;
    }
    final fields = {
      'kind': 'post',
      'id': id,
      'post_kind': kind,
      'audience': audience.wire,
      'epoch': epoch,
      'body': sealedBody,
    };
    final sig = await _step('account_sign', fields);
    final r = await _versionedWrite(
      'PUT',
      '/v1/posts/$id',
      {
        'kind': kind,
        'audience': audience.wire,
        'epoch': epoch,
        'body': sealedBody,
        'signature': sig['signature'],
      },
      fields,
      kind: 'post',
      id: id,
    );
    if (r.status != 200 && r.status != 201 && r.status != 204) {
      throw _failed(r, 'post');
    }
  }

  @override
  Future<void> publishNote(
    String postId,
    String text,
    List<LocalMedia> media,
    Audience audience, {
    void Function(int sent, int total)? progress,
    void Function(List<LocalMedia> media)? onSent,
    bool sensitive = false,
  }) async {
    if (audience == Audience.onlyYou) {
      throw const SocialException('Choose who sees this post.');
    }
    if (text.trim().isEmpty && media.isEmpty) {
      throw const SocialException('Write something or add a photo.');
    }
    final items = media.isEmpty
        ? const <PostMediaItem>[]
        : await _sendAll(
            postId,
            media,
            progress: progress,
            onSent: (d) async => onSent?.call(d),
          );
    await _putPost(
      postId,
      'note',
      audience,
      SharedNote(text: text.trim(), media: items, sensitive: sensitive).toJson(),
    );
  }

  @override
  Future<void> report(
    String kind,
    String id,
    String reason, {
    String? code,
    bool? check,
  }) async {
    final r = await _call(
      'POST',
      '/v1/reports',
      body: {
        'kind': kind,
        'id': id,
        'reason': reason,
        'code': ?code,
        'check': ?check,
      },
    );
    if (r.status == 201 || r.status == 200 || r.status == 204) return;
    if (r.status == 400) throw const SocialException('Say what is wrong.');
    throw _failed(r, 'report');
  }

  @override
  Future<List<String>> messageStops() async {
    final r = await _call('GET', '/v1/message-stops');
    if (r.status == 404) return const []; // an older server has none
    if (r.status != 200) throw _failed(r, 'list');
    return [for (final u in (r.body['people'] as List? ?? const [])) u as String];
  }

  @override
  Future<void> liftMessageStop(String username) async {
    final r = await _call('DELETE', '/v1/message-stops/${Uri.encodeComponent(username)}');
    if (r.status == 204 || r.status == 200 || r.status == 404) return;
    throw _failed(r, 'change');
  }

  @override
  Future<ModStanding?> standing() async {
    final r = await _call('GET', '/v1/me/standing');
    if (r.status == 404) return null;
    if (r.status != 200) throw _failed(r, 'standing');
    return ModStanding.fromJson(r.body);
  }

  @override
  Future<String> appeal(String kind, String id) async {
    final r = await _call('POST', '/v1/appeals/$kind/${Uri.encodeComponent(id)}');
    if (r.status == 200) return r.body['outcome'] as String? ?? 'waiting';
    if (r.status == 409) throw const SocialException('This was appealed already.');
    if (r.status == 410) throw const SocialException('The time to appeal has passed.');
    if (r.status == 404) throw const SocialException('There is nothing to appeal here.');
    throw _failed(r, 'appeal');
  }

  @override
  Future<void> deletePostId(String id) async {
    final r = await _versionedDelete('/v1/posts/$id', kind: 'post', id: id);
    if (r.status == 403) throw SocialException('${r.body['error'] ?? 'This post is kept for now.'}');
    if (r.status != 204 && r.status != 200 && r.status != 404) {
      throw _failed(r, 'post');
    }
    notifyListeners();
  }

  @override
  Future<void> deletePost(FeedPost post) async {
    final r = await _versionedDelete(
      '/v1/posts/${post.id}',
      kind: 'post',
      id: post.id,
    );
    if (r.status != 204 && r.status != 200 && r.status != 404) {
      throw _failed(r, 'post');
    }
    final a = activityOf(post.id);
    if (a != null) await _remember(a, null);
    notifyListeners();
  }

  Future<void> _remember(String activityId, (String, Audience)? v) async {
    if (v == null) {
      _shared.remove(activityId);
    } else {
      _shared[activityId] = v;
    }
    notifyListeners();
    try {
      await _backend.prefsSet(
        '$_prefix$activityId',
        v == null ? '' : '${v.$1} ${v.$2.wire}',
      );
    } on BackendError catch (e) {
      AppLog.add('remember shared post', e);
    }
  }

  // ---- the Feed ----

  /// How many people a Feed page reads one by one (the newest follows first).
  static const _feedPeople = 40;

  @override
  Future<PostBatch> feed({int? before}) async {
    await _loadShared();
    final q = before == null ? '' : '?before=$before';
    final b = await _ok('GET', '/v1/feed$q', 'feed');
    // A list of its own: posts read person by person are added to it.
    final rows = (b['posts'] as List? ?? const []).cast<Map<String, dynamic>>().toList();
    // Where each source's older posts start (null: it has no more).
    final nexts = <int?>[(b['next'] as num?)?.toInt()];
    // Follows the server cannot see: each person's posts are read on their own, without your
    // sign-in (plan-d4-follows.md), and joined with your own and your clubs' posts.
    final pf = _profile.follows;
    if (pf != null) {
      final seen = {for (final r in rows) r['id']};
      final people = [
        for (final e in await pf.entries())
          if (e.direction == FollowDirection.following && e.state == FollowState.accepted) e,
      ]..sort((a, b) => b.changedMs.compareTo(a.changedMs));
      await pf.ensureCollected(_s);
      // Read together, each after its own short random start: the page waits about as long as
      // the slowest one, and the reads do not leave in one burst.
      final pages = await Future.wait([
        for (final e in people.take(_feedPeople))
          pf
              .readPosts(e.username, e.accountId, before: before, pause: pf.staggered())
              .catchError((Object err) {
                AppLog.add('feed person', err);
                return (rows: const <Map<String, dynamic>>[], next: null);
              }),
      ]);
      for (final page in pages) {
        nexts.add(page.next);
        for (final r in page.rows) {
          if (seen.add(r['id'])) rows.add(r);
        }
      }
      rows.sort((a, b) => ((b['created_ms'] as num?) ?? 0).compareTo((a['created_ms'] as num?) ?? 0));
    }
    final out = <FeedPost>[];
    for (final p in completeFeed(rows, nexts)) {
      final post = await _open(p);
      if (post.lock != PostLock.broken) out.add(post);
    }
    // Everything from the highest of these on is shown, so older posts start there.
    final more = nexts.nonNulls;
    return PostBatch(
      out,
      older: more.isEmpty ? null : more.reduce((a, b) => a > b ? a : b),
    );
  }

  @override
  Future<PostBatch> postsOf(String username, {int? before}) async {
    await _loadShared();
    final q = before == null ? '' : '?before=$before';
    // Someone you follow privately: read without sign-in, with their feed token.
    final pf = _profile.follows;
    ({List<Map<String, dynamic>> rows, int? next})? viaToken;
    if (pf != null && username != _s.username) {
      for (final e in await pf.entries()) {
        if (e.direction == FollowDirection.following &&
            e.state == FollowState.accepted &&
            e.username == username) {
          viaToken = await pf.readPosts(username, e.accountId, before: before);
        }
      }
    }
    var page = viaToken;
    if (page == null) {
      final b = await _ok(
        'GET',
        '/v1/people/${Uri.encodeComponent(username)}/posts$q',
        'person posts',
      );
      page = (
        rows: (b['posts'] as List? ?? const []).cast<Map<String, dynamic>>(),
        next: (b['next'] as num?)?.toInt(),
      );
    }
    final out = <FeedPost>[];
    for (final p in page.rows) {
      final post = await _open(p);
      // Only what you can read: a post locked to others is left out, not shown as a lock.
      if (post.lock == PostLock.open) out.add(post);
    }
    return PostBatch(out, older: page.next);
  }

  Future<FeedPost> _open(Map<String, dynamic> p) async {
    final id = p['id'] as String;
    final owner = p['owner'] as String;
    final ownerId = p['owner_account_id'] as String;
    final wire = p['audience'] as String? ?? '';
    final clubId = wire.startsWith('club:') ? wire.substring(5) : null;
    final epoch = (p['epoch'] as num?)?.toInt() ?? 0;
    final audience = clubId == null
        ? Audience.fromWire(wire)
        : (epoch == 0 ? Audience.anyone : Audience.followers);
    final body = p['body'] as String? ?? '';
    final kind = p['kind'] as String? ?? 'activity';
    var lock = PostLock.open;
    SharedActivity? activity;
    SharedNote? note;
    void read(String b64) {
      final j =
          jsonDecode(utf8.decode(base64Decode(b64))) as Map<String, dynamic>;
      if (kind == 'note') {
        note = SharedNote.fromJson(j);
      } else {
        activity = SharedActivity.fromJson(j);
      }
    }

    try {
      final signed = await _verify(owner, {
        'kind': 'post',
        'id': id,
        'post_kind': kind,
        'audience': p['audience'],
        'epoch': epoch,
        'body': body,
        'signature': p['signature'],
      });
      if (!signed) {
        final keys = await _keysOf(owner);
        lock = keys != null && !keys.trusted
            ? PostLock.keysChanged
            : PostLock.broken;
      } else if (epoch == 0) {
        read(body);
      } else {
        lock = clubId == null
            ? await _ensureKey(owner, ownerId, epoch)
            : (await _clubKey(clubId, epoch)
                  ? PostLock.open
                  : PostLock.waitingForKey);
        if (lock == PostLock.open) {
          final opened = await _backend.accountStep('account_content_open', {
            'scope': clubId == null ? 'followers/$ownerId' : 'club/$clubId',
            'epoch': epoch,
            'item': id,
            'sealed': body,
          });
          read(opened['body'] as String);
        }
      }
    } on BackendError catch (e) {
      AppLog.add('open post', e);
      lock = PostLock.broken;
    } on FormatException catch (e) {
      AppLog.add('read post', e);
      lock = PostLock.broken;
    } on TypeError catch (e) {
      AppLog.add('read post', e);
      lock = PostLock.broken;
    }
    final post = FeedPost(
      id: id,
      owner: owner,
      ownerAccountId: ownerId,
      audience: audience,
      epoch: epoch,
      createdMs: (p['created_ms'] as num?)?.toInt() ?? 0,
      cheers: (p['cheers'] as num?)?.toInt() ?? 0,
      cheered: p['cheered'] == true,
      comments: (p['comments'] as num?)?.toInt() ?? 0,
      mine: ownerId == _s.accountId,
      lock: lock,
      activity: activity,
      clubId: clubId,
      note: note,
      kind: kind,
      sensitive: p['sensitive'] == true || (note?.sensitive ?? false) || (activity?.sensitive ?? false),
    );
    if (_needsPass(post)) {
      for (final m in post.media) {
        _mediaPosts[m.id] = post;
      }
      while (_mediaPosts.length > 2000) {
        _mediaPosts.remove(_mediaPosts.keys.first);
      }
    }
    return post;
  }

  // ---- the feed pass (private follows) ----

  /// Photos and videos of followers-only posts by others, by media id, for [mediaPass].
  final _mediaPosts = <String, FeedPost>{};

  /// A followers-only post by someone else, not in a club: the server may not know you follow
  /// them, so calls about it carry their feed pass.
  static bool _needsPass(FeedPost post) =>
      !post.mine && post.clubId == null && !post.plain;

  /// The pass header for a call about [post], or null when none is needed or held.
  Future<Map<String, String>?> _passFor(FeedPost post) async {
    if (!_needsPass(post)) return null;
    final pf = _profile.follows;
    if (pf == null) return null;
    final t = await pf.passFor(post.ownerAccountId, atLeast: post.epoch);
    return t == null ? null : {'x-feed-token': t};
  }

  @override
  Future<String?> mediaPass(String mediaId) async {
    final post = _mediaPosts[mediaId];
    if (post == null) return null;
    return (await _passFor(post))?['x-feed-token'];
  }

  // ---- cheers and comments ----

  @override
  Future<FeedPost> cheer(FeedPost post, bool on) async {
    final r = await _call(
      on ? 'POST' : 'DELETE',
      '/v1/posts/${post.id}/cheer',
      headers: await _passFor(post),
    );
    if (r.status >= 300 && r.status != 409) throw _failed(r, 'post');
    return post.withCheer(on);
  }

  @override
  Future<List<String>> cheerers(FeedPost post) async {
    final b = await _ok(
      'GET',
      '/v1/posts/${post.id}/cheers',
      'post',
      headers: await _passFor(post),
    );
    return (b['people'] as List? ?? const []).cast<String>();
  }

  @override
  Future<List<PostComment>> comments(FeedPost post) async {
    final b = await _ok(
      'GET',
      '/v1/posts/${post.id}/comments',
      'post',
      headers: await _passFor(post),
    );
    final rows = (b['comments'] as List? ?? const [])
        .cast<Map<String, dynamic>>();
    final open = post.plain || await _keyFor(post) == PostLock.open;
    final out = <PostComment>[];
    for (final c in rows) {
      final id = c['id'] as String;
      final author = c['author'] as String;
      final epoch = (c['epoch'] as num?)?.toInt() ?? 0;
      final body = c['body'] as String? ?? '';
      String? text;
      String? replyTo;
      try {
        final ok = await _verify(author, {
          'kind': 'comment',
          'id': id,
          'post_id': post.id,
          'epoch': epoch,
          'body': body,
          'signature': c['signature'],
        });
        if (ok && open) {
          final plain = post.plain
              ? base64Decode(body)
              : base64Decode(
                  (await _backend.accountStep('account_content_open', {
                        'scope': post.scope,
                        'epoch': epoch,
                        'item': id,
                        'sealed': body,
                      }))['body']
                      as String,
                );
          final j = jsonDecode(utf8.decode(plain)) as Map<String, dynamic>;
          text = safeText(j['text'] as String?, max: 2000, multiline: true);
          replyTo = j['reply_to'] as String?;
        }
      } on BackendError catch (e) {
        AppLog.add('open comment', e);
      } on FormatException catch (e) {
        AppLog.add('read comment', e);
      } on TypeError catch (e) {
        AppLog.add('read comment', e);
      }
      out.add(
        PostComment(
          id: id,
          author: author,
          createdMs: (c['created_ms'] as num?)?.toInt() ?? 0,
          text: text,
          replyTo: replyTo,
          mine: author == _s.username,
        ),
      );
    }
    return out;
  }

  /// Longest comment, in characters.
  static const maxComment = 1000;

  @override
  Future<PostComment> comment(
    FeedPost post,
    String text, {
    String? replyTo,
  }) async {
    final t = text.trim();
    if (t.isEmpty) throw const SocialException('Write something first.');
    if (t.length > maxComment) {
      throw const SocialException('That is longer than 1000 characters.');
    }
    final id = newItemId();
    final plain = utf8.encode(
      jsonEncode({'v': 1, 'text': t, 'reply_to': ?replyTo}),
    );
    final String body;
    if (post.plain) {
      body = base64Encode(plain);
    } else {
      if (await _keyFor(post) != PostLock.open) {
        throw const SocialException(
          'The key for this post is not on this phone yet.',
        );
      }
      body =
          (await _step('account_content_seal', {
                'scope': post.scope,
                'epoch': post.epoch,
                'item': id,
                'body': base64Encode(plain),
              }))['sealed']
              as String;
    }
    final epoch = post.plain ? 0 : post.epoch;
    final fields = {
      'kind': 'comment',
      'id': id,
      'post_id': post.id,
      'epoch': epoch,
      'body': body,
    };
    final sig = await _step('account_sign', fields);
    final r = await _versionedWrite(
      'PUT',
      '/v1/posts/${post.id}/comments/$id',
      {'epoch': epoch, 'body': body, 'signature': sig['signature']},
      fields,
      kind: 'comment',
      id: id,
      parent: post.id,
      headers: await _passFor(post),
    );
    if (r.status != 200 && r.status != 201 && r.status != 204) {
      throw _failed(r, 'post');
    }
    return PostComment(
      id: id,
      author: _s.username,
      createdMs: DateTime.now().millisecondsSinceEpoch,
      text: t,
      replyTo: replyTo,
      mine: true,
    );
  }

  @override
  Future<void> deleteComment(FeedPost post, PostComment c) async {
    final r = await _versionedDelete(
      '/v1/posts/${post.id}/comments/${c.id}',
      kind: 'comment',
      id: c.id,
      parent: post.id,
      headers: await _passFor(post),
    );
    if (r.status != 204 && r.status != 200 && r.status != 404) {
      throw _failed(r, 'comment');
    }
  }

  // ---- alerts ----

  int _newest = 0;

  @override
  Future<List<Alert>> alerts() async {
    await _loadShared();
    final b = await _ok('GET', '/v1/notifications', 'alerts');
    final rows = (b['notifications'] as List? ?? const [])
        .cast<Map<String, dynamic>>();
    final list = [
      for (final n in rows)
        Alert(
          id: (n['id'] as num).toInt(),
          kind: n['kind'] as String? ?? '',
          actor: n['actor'] as String?,
          target: n['target'] as String? ?? '',
          createdMs: (n['created_ms'] as num?)?.toInt() ?? 0,
          read: n['read'] == true,
          rule: n['rule'] as String?,
          decided: n['decided'] as String?,
        ),
    ];
    _newest = list.fold(0, (m, a) => max(m, a.id));
    final unread = (b['unread'] as num?)?.toInt() ?? 0;
    if (unread != _unread) {
      _unread = unread;
      notifyListeners();
    }
    return list;
  }

  @override
  Future<void> markAlertsRead() async {
    if (_newest == 0) return;
    final r = await _call(
      'POST',
      '/v1/notifications/read',
      body: {'up_to': _newest},
    );
    if (r.status >= 300) throw _failed(r, 'alerts');
    _unread = 0;
    notifyListeners();
  }

  // ---- messages ----

  int _unreadMessages = 0;
  @override
  int get unreadMessages => _unreadMessages;

  /// Longest message, in characters.
  static const maxMessage = 4000;

  Chat _chat(Map<String, dynamic> j) => Chat(
    id: j['id'] as String,
    members: (j['members'] as List? ?? const []).cast<String>(),
    lastSeq: (j['last_seq'] as num?)?.toInt() ?? 0,
    lastMs: (j['last_ms'] as num?)?.toInt() ?? 0,
    unread: (j['unread'] as num?)?.toInt() ?? 0,
    muted: j['muted'] == true,
    clearedSeq: (j['cleared_seq'] as num?)?.toInt() ?? 0,
  );

  @override
  Future<void> deleteChat(Chat chat) async {
    final r = await _call(
      'POST',
      '/v1/conversations/${chat.id}/clear',
      body: {'up_to': chat.lastSeq},
    );
    if (r.status >= 300) throw _failed(r, 'conversation');
  }

  @override
  Future<List<Chat>> chats() async {
    await _acceptChatRequests();
    final b = await _ok('GET', '/v1/conversations', 'conversation');
    final list = [
      for (final c
          in (b['conversations'] as List? ?? const [])
              .cast<Map<String, dynamic>>())
        _chat(c),
    ];
    final unread = list.fold<int>(0, (n, c) => n + (c.muted ? 0 : c.unread));
    if (unread != _unreadMessages) {
      _unreadMessages = unread;
      notifyListeners();
    }
    return list;
  }

  /// Someone's keys with their claim, for sealing a key to them: exactly the ones this phone
  /// checked (pins and ledger), never read again from the server, which could answer the second
  /// time with its own (review 2026-12-01, core 2). Your own come from this phone. Null when
  /// they have none, or their keys changed since this phone last saw them.
  Future<Map<String, Object?>?> _recipient(String username) async {
    final keys = await _keysOf(username);
    if (keys == null || !keys.trusted) return null;
    return {
      'username': username,
      'account_id': keys.accountId,
      'public': keys.public,
      'claim': keys.claim,
    };
  }

  /// Seals [scope]'s key for [epoch] to everyone in [usernames]; throws naming anyone left out.
  Future<List<Map<String, Object?>>> _sealChatKey(
    String scope,
    int epoch,
    List<String> usernames,
  ) async {
    final recipients = <Map<String, Object?>>[];
    final leftOut = <String>[];
    for (final u in usernames) {
      final r = await _recipient(u);
      if (r == null) {
        leftOut.add(u);
      } else {
        recipients.add(r);
      }
    }
    if (leftOut.isNotEmpty) {
      throw SocialException(
        'Messages to ${leftOut.join(', ')} cannot be locked yet: their keys are missing or changed. Check their safety code on their profile.',
      );
    }
    final sealed = await _step('account_group_seal', {
      'scope': scope,
      'epoch': epoch,
      'account_id': _s.accountId,
      'recipients': recipients,
    });
    final refused = (sealed['refused'] as List? ?? const []).cast<String>();
    if (refused.isNotEmpty) {
      throw SocialException(
        'Messages to ${refused.join(', ')} cannot be locked: their keys did not check out.',
      );
    }
    return [
      for (final e
          in (sealed['envelopes'] as List).cast<Map<String, dynamic>>())
        Map<String, Object?>.from(e),
    ];
  }

  /// The people this phone follows or is followed by (approved): who chats are with, now that
  /// the server keeps no follow list (plan-d4-follows.md). Null without that.
  Future<Set<String>?> _connected() async {
    final pf = _profile.follows;
    // Until the move-over has run, the server's old list still decides.
    if (pf == null || !pf.moved) return null;
    return {
      for (final e in await pf.entries())
        if (e.state == FollowState.accepted) e.username,
    };
  }

  /// Chat requests (the server cannot tell who follows whom, so a chat with someone outside its
  /// old list starts as one): this phone accepts those from people it follows or who follow it,
  /// and leaves the rest unseen, as before, when such chats could not be started at all.
  Future<void> _acceptChatRequests() async {
    final people = await _connected();
    if (people == null) return;
    final r = await _call('GET', '/v1/conversations?requests=true');
    if (r.status != 200) return;
    for (final c in (r.body['conversations'] as List? ?? const []).cast<Map<String, dynamic>>()) {
      // The one who brought you in (started the chat, or added you) must be someone you know:
      // a stranger adding one of your follows to a group does not get through.
      final by = c['invited_by'];
      if (by is String && by.isNotEmpty && people.contains(by)) {
        await _call('POST', '/v1/conversations/${c['id']}/accept');
      }
    }
  }

  @override
  Future<Chat> startChat(List<String> usernames) async {
    final s = _s;
    final others = [
      for (final u in usernames.toSet())
        if (u != s.username) u,
    ];
    if (others.isEmpty) {
      throw const SocialException('Choose someone to message.');
    }
    final people = await _connected();
    if (people != null && !others.every(people.contains)) {
      throw const SocialException(
        'You can message only people you follow or who follow you.',
      );
    }
    // The chat you already have with exactly these people opens again (one you deleted too),
    // rather than a second one beside it.
    final want = {s.username, ...others};
    for (final c in await chats()) {
      final have = c.members.toSet();
      if (have.length == want.length && have.containsAll(want)) return c;
    }
    final id = newItemId();
    final scope = 'conversation/$id';
    await _step('account_group_new', {'scope': scope, 'epoch': 1});
    final envelopes = await _sealChatKey(scope, 1, [s.username, ...others]);
    final r = await _call(
      'POST',
      '/v1/conversations',
      body: {'id': id, 'members': others, 'envelopes': envelopes},
    );
    if (r.status == 403) {
      throw const SocialException(
        'You can message people you follow or who follow you.',
      );
    }
    if (r.status != 200 && r.status != 201) throw _failed(r, 'conversation');
    return Chat(
      id: id,
      members: [s.username, ...others],
      lastSeq: 0,
      lastMs: 0,
      unread: 0,
    );
  }

  /// Makes sure this phone holds the conversation's key for [epoch], opening the envelope it
  /// was sent (checked against whoever sealed it). False when it cannot.
  Future<bool> _chatKey(Chat chat, int epoch) async {
    final has = await _step('account_group_has', {
      'scope': chat.scope,
      'epoch': epoch,
    });
    if (has['has'] == true) return true;
    final b = await _ok(
      'GET',
      '/v1/conversations/${chat.id}/keys',
      'conversation',
    );
    final env = (b['keys'] as List? ?? const [])
        .cast<Map<String, dynamic>>()
        .where((k) => (k['epoch'] as num?)?.toInt() == epoch)
        .firstOrNull;
    final by = env?['sealed_by'] as String?;
    final byId = env?['sealed_by_account_id'] as String?;
    if (env == null || by == null || byId == null) return false;
    // Only someone shown in the chat may hand out its key, under their own checked keys: not a
    // name the server made up (review 2026-12-01, core 3).
    if (!chat.members.contains(by)) {
      AppLog.add('open conversation key', 'sealed by someone who is not in the chat');
      return false;
    }
    final keys = await _keysOf(by);
    if (keys == null || !keys.trusted || keys.accountId != byId) return false;
    try {
      await _identityReady();
      await _backend.accountStep('account_group_open', {
        'scope': chat.scope,
        'epoch': epoch,
        'account_id': _s.accountId,
        'sender_account_id': byId,
        'sender_public': keys.public,
        'envelope': env['envelope'],
      });
      return true;
    } on BackendError catch (e) {
      AppLog.add('open conversation key', e);
      return false;
    }
  }

  /// The conversation's current epoch, making the next one when someone left (any member may)
  /// and sealing it for members who joined since.
  Future<int> _currentEpoch(Chat chat) async {
    final st = await _ok(
      'GET',
      '/v1/conversations/${chat.id}/keys/status',
      'conversation',
    );
    var epoch = (st['epoch'] as num?)?.toInt() ?? 0;
    if (st['needs_rotation'] == true || epoch == 0) {
      final view = await _ok(
        'GET',
        '/v1/conversations/${chat.id}',
        'conversation',
      );
      final members = (view['members'] as List? ?? chat.members)
          .map((m) => m is Map ? m['username'] as String : m as String)
          .toList();
      final next = epoch + 1;
      await _step('account_group_new', {'scope': chat.scope, 'epoch': next});
      final envelopes = await _sealChatKey(chat.scope, next, members);
      final r = await _call(
        'POST',
        '/v1/conversations/${chat.id}/keys',
        body: {'epoch': next, 'envelopes': envelopes},
      );
      // 409: another member made it first; use theirs.
      if (r.status == 409) return _currentEpoch(chat);
      if (r.status >= 300) throw _failed(r, 'conversation');
      return next;
    }
    final missing = (st['missing'] as List? ?? const []).cast<String>();
    if (missing.isNotEmpty && await _chatKey(chat, epoch)) {
      final envelopes = await _sealChatKey(chat.scope, epoch, missing);
      final r = await _call(
        'PUT',
        '/v1/conversations/${chat.id}/keys/$epoch',
        body: {'envelopes': envelopes},
      );
      if (r.status >= 300 && r.status != 409) throw _failed(r, 'conversation');
    }
    return epoch;
  }

  @override
  Future<List<ChatMessage>> messages(Chat chat, {int after = 0}) async {
    final out = <ChatMessage>[];
    var from = after;
    while (true) {
      final b = await _ok(
        'GET',
        '/v1/conversations/${chat.id}/messages?after=$from',
        'conversation',
      );
      final rows = (b['messages'] as List? ?? const [])
          .cast<Map<String, dynamic>>();
      for (final m in rows) {
        out.add(await _openMessage(chat, m));
        from = (m['seq'] as num).toInt();
      }
      if (b['more'] != true || rows.isEmpty) break;
    }
    return out;
  }

  Future<ChatMessage> _openMessage(Chat chat, Map<String, dynamic> m) async {
    final id = m['id'] as String;
    final sender = m['sender'] as String;
    final epoch = (m['epoch'] as num?)?.toInt() ?? 0;
    final body = m['body'] as String? ?? '';
    String? text;
    try {
      final ok = await _verify(sender, {
        'kind': 'message',
        'id': id,
        'conversation_id': chat.id,
        'epoch': epoch,
        'body': body,
        'signature': m['signature'],
      });
      if (ok && await _chatKey(chat, epoch)) {
        final opened = await _backend.accountStep('account_content_open', {
          'scope': chat.scope,
          'epoch': epoch,
          'item': id,
          'sealed': body,
        });
        final j = jsonDecode(
          utf8.decode(base64Decode(opened['body'] as String)),
        ) as Map<String, dynamic>;
        text = safeText(j['text'] as String?, max: 4000, multiline: true);
      }
    } on BackendError catch (e) {
      AppLog.add('open message', e);
    } on FormatException catch (e) {
      AppLog.add('read message', e);
    } on TypeError catch (e) {
      AppLog.add('read message', e);
    }
    return ChatMessage(
      seq: (m['seq'] as num).toInt(),
      id: id,
      sender: sender,
      createdMs: (m['created_ms'] as num?)?.toInt() ?? 0,
      text: text,
      mine: sender == _s.username,
    );
  }

  @override
  Future<ChatMessage> send(Chat chat, String text) async {
    final t = text.trim();
    if (t.isEmpty) throw const SocialException('Write something first.');
    if (t.length > maxMessage) {
      throw const SocialException('That is longer than 4000 characters.');
    }
    final epoch = await _currentEpoch(chat);
    if (!await _chatKey(chat, epoch)) {
      throw const SocialException(
        'The key for this conversation is not on this phone yet.',
      );
    }
    final id = newItemId();
    final body =
        (await _step('account_content_seal', {
              'scope': chat.scope,
              'epoch': epoch,
              'item': id,
              'body': base64Encode(
                utf8.encode(jsonEncode({'v': 1, 'text': t})),
              ),
            }))['sealed']
            as String;
    final sig = await _step('account_sign', {
      'kind': 'message',
      'id': id,
      'conversation_id': chat.id,
      'epoch': epoch,
      'body': body,
    });
    final r = await _call(
      'PUT',
      '/v1/conversations/${chat.id}/messages/$id',
      body: {'epoch': epoch, 'body': body, 'signature': sig['signature']},
    );
    if (r.status == 403) {
      throw const SocialException('You cannot message this person any more.');
    }
    if (r.status != 200 && r.status != 201) throw _failed(r, 'conversation');
    return ChatMessage(
      seq: (r.body['seq'] as num?)?.toInt() ?? chat.lastSeq + 1,
      id: id,
      sender: _s.username,
      createdMs: DateTime.now().millisecondsSinceEpoch,
      text: t,
      mine: true,
    );
  }

  @override
  Future<void> markChatRead(Chat chat, int seq) async {
    final r = await _call(
      'POST',
      '/v1/conversations/${chat.id}/read',
      body: {'seq': seq},
    );
    if (r.status >= 300) throw _failed(r, 'conversation');
    final left = (_unreadMessages - chat.unread).clamp(0, 1 << 30);
    if (left != _unreadMessages) {
      _unreadMessages = left;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _account.removeListener(_sessionChanged);
    super.dispose();
  }
}
