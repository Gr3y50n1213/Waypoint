import 'dart:async';

import 'safe_text.dart';

import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'account_service.dart';
import 'backend.dart';
import 'diagnostics.dart';
import 'ledger_join.dart';
import 'medals.dart';
import 'private_follows.dart';

/// Why a profile call failed, in the terms a screen reacts to.
enum ProfileProblem {
  offline,
  signedOut,
  notFound,
  tooMany,
  photoRefused,
  notAProfileCode,
  other,
}

class ProfileException implements Exception {
  ProfileException(this.problem, this.message);
  final ProfileProblem problem;
  final String message;
  @override
  String toString() => message;
}

/// Which photo.
enum PhotoKind { avatar, cover }

/// Shows the crop screen for a picked picture; the part to keep, or null when cancelled.
typedef PhotoCropper = Future<PhotoCrop?> Function(Uint8List preview);

/// How you stand to someone.
enum Relation { self, none, requested, following }

class MyProfile {
  const MyProfile({
    required this.username,
    required this.displayName,
    required this.bio,
    required this.isPublic,
    required this.findable,
    required this.followers,
    required this.following,
    required this.requests,
    required this.hasAvatar,
    required this.hasCover,
    required this.photoRev,
    this.avatarEpoch = 0,
    this.coverEpoch = 0,
    this.bioLockedEpoch = 0,
    this.medalsLockedEpoch = 0,
    this.badge,
  });
  final String username;
  final String displayName;
  final String bio;

  /// The club shown beside your name, while it may be (a public club, a public profile).
  final ShownClub? badge;

  /// On a private profile: the follower key epoch locking the shown medals (0: none).
  final int medalsLockedEpoch;
  final bool isPublic;
  final bool findable;
  final int followers;
  final int following;
  final int requests;
  final bool hasAvatar;
  final bool hasCover;
  final int photoRev;

  /// On a private profile: the follower key epoch locking each photo and the followers' copy of
  /// the bio (0: none yet).
  final int avatarEpoch;
  final int coverEpoch;
  final int bioLockedEpoch;

  /// What to call the person: the display name, else the username.
  String get shownName => displayName.isEmpty ? username : displayName;

  /// The same profile with [bio] (a private profile's bio, opened on this phone).
  MyProfile withBio(String bio) => MyProfile(
    username: username,
    displayName: displayName,
    bio: bio,
    isPublic: isPublic,
    findable: findable,
    followers: followers,
    following: following,
    requests: requests,
    hasAvatar: hasAvatar,
    hasCover: hasCover,
    photoRev: photoRev,
    avatarEpoch: avatarEpoch,
    coverEpoch: coverEpoch,
    bioLockedEpoch: bioLockedEpoch,
    medalsLockedEpoch: medalsLockedEpoch,
    badge: badge,
  );

  /// The same profile with counts from this phone's follow list (the server no longer keeps
  /// the list, so its own counts of your followers and requests are out of date).
  MyProfile withCounts(int followers, int following, int requests) => MyProfile(
    username: username,
    displayName: displayName,
    bio: bio,
    isPublic: isPublic,
    findable: findable,
    followers: followers,
    following: following,
    requests: requests,
    hasAvatar: hasAvatar,
    hasCover: hasCover,
    photoRev: photoRev,
    avatarEpoch: avatarEpoch,
    coverEpoch: coverEpoch,
    bioLockedEpoch: bioLockedEpoch,
    medalsLockedEpoch: medalsLockedEpoch,
    badge: badge,
  );

  factory MyProfile.fromJson(Map<String, dynamic> j) => MyProfile(
    username: j['username'] as String,
    displayName: safeText(j['display_name'] as String?, max: 40),
    bio: safeText(j['bio'] as String?, max: 200, multiline: true),
    isPublic: j['public'] == true,
    findable: j['findable'] == true,
    followers: (j['followers'] as num?)?.toInt() ?? 0,
    following: (j['following'] as num?)?.toInt() ?? 0,
    requests: (j['requests'] as num?)?.toInt() ?? 0,
    hasAvatar: j['has_avatar'] == true,
    hasCover: j['has_cover'] == true,
    photoRev: (j['photo_rev'] as num?)?.toInt() ?? 0,
    avatarEpoch: (j['avatar_epoch'] as num?)?.toInt() ?? 0,
    coverEpoch: (j['cover_epoch'] as num?)?.toInt() ?? 0,
    bioLockedEpoch: (j['bio_locked_epoch'] as num?)?.toInt() ?? 0,
    medalsLockedEpoch: (j['medals_locked_epoch'] as num?)?.toInt() ?? 0,
    badge: ShownClub.fromJson(j['badge']),
  );
}

/// One club shown beside a name (phase F1): chosen by the person, only a public club.
class ShownClub {
  const ShownClub(this.clubId, this.name);
  final String clubId;
  final String name;

  static ShownClub? fromJson(Object? j) {
    if (j is! Map || j['club_id'] is! String || j['name'] is! String) return null;
    final name = safeText(j['name'] as String, max: 60);
    return name.isEmpty ? null : ShownClub(j['club_id'] as String, name);
  }
}

/// Medals a profile shows (a JSON list of key and earned_ms), kept to known, plainly shaped keys.
List<Medal>? medalsFrom(Object? j) {
  if (j is! List) return null;
  final key = RegExp(r'^[a-z0-9:]{1,40}$');
  return [
    for (final m in j.take(60))
      if (m is Map && m['key'] is String && key.hasMatch(m['key'] as String) && m['earned_ms'] is num)
        Medal(key: m['key'] as String, earnedMs: (m['earned_ms'] as num).toInt()),
  ].where((m) => m.mark.isNotEmpty).toList();
}

/// Someone else's profile as the server lets you see it.
class PersonView {
  const PersonView({
    required this.username,
    required this.displayName,
    required this.isPublic,
    required this.relation,
    required this.followsYou,
    this.bio,
    this.followers,
    this.following,
    this.hasAvatar = false,
    this.hasCover = false,
    this.photoRev = 0,
    this.keyCheck = KeyCheck.none,
    this.safetyWords,
    this.fingerprint,
    this.lockedAvatar = 0,
    this.lockedCover = 0,
    this.lockedRev = 0,
    this.lockedBio,
    this.lockedBioEpoch = 0,
    this.medals,
    this.lockedMedals,
    this.lockedMedalsEpoch = 0,
    this.badge,
  });
  final String username;

  /// The club they show beside their name.
  final ShownClub? badge;

  /// The medals they chose to show (null: none, or locked and not opened).
  final List<Medal>? medals;

  /// A private profile's shown medals, sealed for its approved followers (base64).
  final String? lockedMedals;
  final int lockedMedalsEpoch;

  /// The same view with [shown] medals (opened from the locked copy, or your own).
  PersonView withMedals(List<Medal>? shown) => PersonView(
    username: username,
    displayName: displayName,
    isPublic: isPublic,
    relation: relation,
    followsYou: followsYou,
    bio: bio,
    followers: followers,
    following: following,
    hasAvatar: hasAvatar,
    hasCover: hasCover,
    photoRev: photoRev,
    keyCheck: keyCheck,
    safetyWords: safetyWords,
    fingerprint: fingerprint,
    lockedAvatar: lockedAvatar,
    lockedCover: lockedCover,
    lockedRev: lockedRev,
    lockedBio: lockedBio,
    lockedBioEpoch: lockedBioEpoch,
    medals: shown,
    lockedMedals: lockedMedals,
    lockedMedalsEpoch: lockedMedalsEpoch,
    badge: badge,
  );

  /// A private profile's photos and bio, sealed for its approved followers: the follower key
  /// epoch of each (0: none), and the sealed bio (base64).
  final int lockedAvatar;
  final int lockedCover;
  final int lockedRev;
  final String? lockedBio;
  final int lockedBioEpoch;

  /// The same view with what this phone could open of a private profile.
  PersonView opened({String? bio, required bool avatar, required bool cover}) => PersonView(
    username: username,
    displayName: displayName,
    isPublic: isPublic,
    relation: relation,
    followsYou: followsYou,
    bio: bio ?? this.bio,
    followers: followers,
    following: following,
    hasAvatar: avatar,
    hasCover: cover,
    photoRev: lockedRev,
    keyCheck: keyCheck,
    safetyWords: safetyWords,
    fingerprint: fingerprint,
    badge: badge,
  );
  final String displayName;
  final bool isPublic;
  final Relation relation;
  final bool followsYou;

  /// What this phone knows about the person's identity keys.
  final KeyCheck keyCheck;

  /// Their safety code, to compare in person (eight groups of four characters).
  final String? safetyWords;
  final String? fingerprint;

  /// Following is not offered while the keys look wrong.
  bool get keysWarn =>
      keyCheck == KeyCheck.changed ||
      keyCheck == KeyCheck.codeMismatch ||
      keyCheck == KeyCheck.invalid;

  /// The same view with the relation from this phone's own follow list.
  PersonView withRelation(Relation r, {required bool followsYou}) => PersonView(
    username: username,
    displayName: displayName,
    isPublic: isPublic,
    relation: r,
    followsYou: followsYou,
    bio: bio,
    followers: followers,
    following: following,
    hasAvatar: hasAvatar,
    hasCover: hasCover,
    photoRev: photoRev,
    keyCheck: keyCheck,
    safetyWords: safetyWords,
    fingerprint: fingerprint,
    lockedAvatar: lockedAvatar,
    lockedCover: lockedCover,
    lockedRev: lockedRev,
    lockedBio: lockedBio,
    lockedBioEpoch: lockedBioEpoch,
    medals: medals,
    lockedMedals: lockedMedals,
    lockedMedalsEpoch: lockedMedalsEpoch,
    badge: badge,
  );

  PersonView withKeys(KeyCheck check, {String? words, String? fingerprint}) =>
      PersonView(
        username: username,
        displayName: displayName,
        isPublic: isPublic,
        relation: relation,
        followsYou: followsYou,
        bio: bio,
        followers: followers,
        following: following,
        hasAvatar: hasAvatar,
        hasCover: hasCover,
        photoRev: photoRev,
        keyCheck: check,
        safetyWords: words,
        fingerprint: fingerprint,
        lockedAvatar: lockedAvatar,
        lockedCover: lockedCover,
        lockedRev: lockedRev,
        lockedBio: lockedBio,
        lockedBioEpoch: lockedBioEpoch,
        medals: medals,
        lockedMedals: lockedMedals,
        lockedMedalsEpoch: lockedMedalsEpoch,
        badge: badge,
      );
  final String? bio;
  final int? followers;
  final int? following;
  final bool hasAvatar;
  final bool hasCover;
  final int photoRev;

  String get shownName => displayName.isEmpty ? username : displayName;

  /// A private profile you are not the owner of: only the name shows.
  bool get locked => !isPublic && relation != Relation.self;

  factory PersonView.fromJson(Map<String, dynamic> j) => PersonView(
    username: j['username'] as String,
    displayName: safeText(j['display_name'] as String?, max: 40),
    isPublic: j['public'] == true,
    relation: switch (j['relation']) {
      'self' => Relation.self,
      'requested' => Relation.requested,
      'following' => Relation.following,
      _ => Relation.none,
    },
    followsYou: j['follows_you'] == true,
    bio: j['bio'] == null
        ? null
        : safeText(j['bio'] as String?, max: 200, multiline: true),
    followers: (j['followers'] as num?)?.toInt(),
    following: (j['following'] as num?)?.toInt(),
    hasAvatar: j['has_avatar'] == true,
    hasCover: j['has_cover'] == true,
    photoRev: (j['photo_rev'] as num?)?.toInt() ?? 0,
    lockedAvatar: ((j['locked'] as Map?)?['avatar_epoch'] as num?)?.toInt() ?? 0,
    lockedCover: ((j['locked'] as Map?)?['cover_epoch'] as num?)?.toInt() ?? 0,
    lockedRev: ((j['locked'] as Map?)?['photo_rev'] as num?)?.toInt() ?? 0,
    lockedBio: (j['locked'] as Map?)?['bio'] as String?,
    lockedBioEpoch: ((j['locked'] as Map?)?['bio_epoch'] as num?)?.toInt() ?? 0,
    medals: medalsFrom(j['medals']),
    lockedMedals: (j['locked'] as Map?)?['medals'] as String?,
    lockedMedalsEpoch: ((j['locked'] as Map?)?['medals_epoch'] as num?)?.toInt() ?? 0,
    badge: ShownClub.fromJson(j['badge']),
  );
}

/// What this phone knows about someone's identity keys (core/src/identity.rs).
enum KeyCheck {
  /// They have no keys yet (an account from before identity keys).
  none,

  /// Seen for the first time; remembered from now on.
  firstSeen,

  /// The same keys as last time.
  same,

  /// The keys match the code that was scanned.
  matchesCode,

  /// Different from the keys this phone remembered. The server may have swapped them, or the
  /// account was deleted and the name taken again.
  changed,

  /// Different from the keys in the code that was scanned.
  codeMismatch,

  /// The keys or their signed claim do not check out.
  invalid,
}

/// What the last follower-key step did.
/// Someone's published identity keys, checked against their claim and what this phone remembers
/// (see [ProfileService.keysOf]). Only [trusted] keys may be used to open or check what they send.
class PersonKeys {
  const PersonKeys({
    required this.username,
    required this.accountId,
    required this.public,
    required this.claim,
    required this.check,
  });
  final String username;
  final String accountId;

  /// The published public keys, base64.
  final String public;

  /// The claim that came with exactly those keys, base64. Keys are sealed to this pair, the one
  /// checked, never to a second reading of them (review 2026-12-01, core 2).
  final String claim;
  final KeyCheck check;

  bool get trusted =>
      check == KeyCheck.firstSeen ||
      check == KeyCheck.same ||
      check == KeyCheck.matchesCode;
}

class FollowerKeys {
  const FollowerKeys({
    this.epoch = 0,
    this.sealedFor = const [],
    this.leftOut = const [],
  });

  /// The current epoch (0 before the first).
  final int epoch;

  /// Who was sent the key this time.
  final List<String> sealedFor;

  /// Followers not sent the key because their keys changed or do not check out.
  final List<String> leftOut;
}

/// A line in a list of people.
class PersonEntry {
  const PersonEntry({
    required this.username,
    required this.displayName,
    required this.isPublic,
    required this.sinceMs,
    this.hasAvatar = false,
    this.photoRev = 0,
  });
  final String username;
  final String displayName;
  final bool isPublic;
  final int sinceMs;

  /// They have a public photo, and which version (a new one has a new number).
  final bool hasAvatar;
  final int photoRev;

  String get shownName => displayName.isEmpty ? username : displayName;

  factory PersonEntry.fromJson(Map<String, dynamic> j) => PersonEntry(
    username: j['username'] as String,
    displayName: safeText(j['display_name'] as String?, max: 40),
    isPublic: j['public'] == true,
    sinceMs: (j['since_ms'] as num?)?.toInt() ?? 0,
    hasAvatar: j['has_avatar'] == true,
    photoRev: (j['photo_rev'] as num?)?.toInt() ?? 0,
  );
}

const _codeV1 = 'waypoint-profile:1:';
const _codeV2 = 'waypoint-profile:2:';

/// What a profile code says: whose profile, and (version 2) the fingerprint of their keys.
class ProfileCode {
  const ProfileCode(this.username, [this.fingerprint]);
  final String username;
  final String? fingerprint;
}

/// The text a profile's QR code carries. With a [fingerprint]:
/// `waypoint-profile:2:<fingerprint, 64 hex>:<username>@<server>`; without one (keys not made
/// yet) version 1, `waypoint-profile:1:<username>@<server>`. Both stay readable.
String profileCodeFor(String username, String server, {String? fingerprint}) =>
    fingerprint == null
    ? '$_codeV1$username@$server'
    : '$_codeV2$fingerprint:$username@$server';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');

/// The profile in a code for [server], or null when the text is something else.
ProfileCode? parseProfileCode(String text, String server) {
  final t = text.trim();
  String rest;
  String? fp;
  if (t.startsWith(_codeV1)) {
    rest = t.substring(_codeV1.length);
  } else if (t.startsWith(_codeV2)) {
    rest = t.substring(_codeV2.length);
    final colon = rest.indexOf(':');
    if (colon != 64) return null;
    fp = rest.substring(0, 64).toLowerCase();
    if (!_hex64.hasMatch(fp)) return null;
    rest = rest.substring(65);
  } else {
    return null;
  }
  final at = rest.lastIndexOf('@');
  if (at < 0) return null;
  if (rest.substring(at + 1).toLowerCase() != server.toLowerCase()) return null;
  final user = normalizeUsername(rest.substring(0, at));
  return user == null ? null : ProfileCode(user, fp);
}

abstract class ProfileService extends ChangeNotifier {
  /// False without a server: the profile screens stay hidden.
  bool get available;

  /// Your own profile, as last read from the server. Null when signed out or not read yet.
  MyProfile? get mine;

  /// The server this build talks to, as written in profile codes ("host:port").
  String get server;

  /// Reads your profile again. Null when signed out.
  Future<MyProfile?> refresh();

  /// Saves the text and the two switches. Going public sends the photos kept on this phone.
  Future<MyProfile> save({
    required String displayName,
    required String bio,
    required bool isPublic,
    required bool findable,
  });

  /// Your own photo as kept on this phone, or null.
  Future<Uint8List?> myPhoto(PhotoKind kind);

  /// Lets the person choose a picture, then place it with [crop] (the crop screen; the middle
  /// without it), makes it small and plain, keeps it on this phone, and sends it when the profile
  /// is public. False when they cancelled.
  Future<bool> choosePhoto(PhotoKind kind, {PhotoCropper? crop});
  Future<void> removePhoto(PhotoKind kind);

  /// Shows [shown] medals on your profile (empty: none): in the clear on a public profile, locked
  /// for your approved followers on a private one. Without a server: nothing.
  Future<void> showMedals(List<Medal> shown) async {}

  /// Shows [clubId]'s name beside yours ("": none). Only a public club you are in, on a public
  /// profile; the server refuses anything else. Without a server: nothing.
  Future<void> setBadge(String clubId) async {}

  /// Someone else's public photo.
  Future<Uint8List?> photoOf(PersonView person, PhotoKind kind);

  /// The public photo of someone in a list (followers, following, search), or null.
  Future<Uint8List?> avatarOf(PersonEntry person) async => null;

  /// Someone's profile, with their keys checked against what this phone remembers and, when they
  /// came from a scanned code, against [expectedFingerprint].
  Future<PersonView> person(String username, {String? expectedFingerprint});

  /// Someone's display name and picture for a card in the Feed, from a short-lived cache on
  /// this phone; null when they cannot be looked up (offline, signed out).
  Future<(String, Uint8List?, String?)?> face(String username) async => null;

  /// After checking with the person, remembers their new keys.
  Future<void> trustKeys(String username, String fingerprint);

  /// Someone's identity keys (or your own), checked, or null when they have none. Read once per
  /// session and remembered.
  Future<PersonKeys?> keysOf(String username);

  /// Your own safety code, once your identity keys exist on this phone.
  String? get mySafetyWords;

  /// Opens your identity keys on this phone if they are not open yet (they are needed to open
  /// any key sealed to you, and to sign). Cheap once open. Without it, keys only opened when the
  /// profile was refreshed (the You tab), so after a restart club, follower and message keys
  /// stayed shut until then.
  Future<void> ensureIdentity();

  /// Keeps the follower key up to date in the background: makes the first epoch, a new one after
  /// someone stopped following, and seals the current key for new followers. Followers whose keys
  /// do not check out are left out and named in the result. Runs after every refresh.
  Future<FollowerKeys> syncFollowerKeys();

  /// Follows the server cannot see, when this app uses them (plan-d4-follows.md).
  PrivateFollows? get follows => null;
  Future<List<PersonEntry>> search(String query);
  Future<Relation> follow(String username);
  Future<void> unfollow(String username);
  Future<List<PersonEntry>> followers();
  Future<List<PersonEntry>> following();

  /// Everyone you follow or asked to follow, by username, with where it stands: for Follow back.
  Future<Map<String, Relation>> myFollows() async => {
    for (final p in await following()) p.username: Relation.following,
  };
  Future<List<PersonEntry>> requests();
  Future<List<PersonEntry>> blocked();
  Future<void> approve(String username);
  Future<void> decline(String username);
  Future<void> removeFollower(String username);
  Future<void> block(String username);
  Future<void> unblock(String username);

  /// The QR text for your profile, or null when signed out.
  String? get myCode;

  /// The profile in a scanned or pasted code. Throws [ProfileProblem.notAProfileCode].
  ProfileCode readCode(String text);

  /// Removes the photos kept on this phone for the account [owner] (after it is deleted).
  Future<void> forgetLocalPhotos(String owner);

  /// Forgets what was read, on sign-out.
  void clear();
}

class NoProfileService extends ProfileService {
  @override
  bool get available => false;
  @override
  MyProfile? get mine => null;
  @override
  String get server => '';
  @override
  String? get myCode => null;
  ProfileException _no() =>
      ProfileException(ProfileProblem.signedOut, 'Profiles need an account.');
  @override
  Future<MyProfile?> refresh() async => null;
  @override
  Future<MyProfile> save({
    required String displayName,
    required String bio,
    required bool isPublic,
    required bool findable,
  }) => throw _no();
  @override
  Future<Uint8List?> myPhoto(PhotoKind kind) async => null;
  @override
  Future<bool> choosePhoto(PhotoKind kind, {PhotoCropper? crop}) => throw _no();
  @override
  Future<void> removePhoto(PhotoKind kind) => throw _no();
  @override
  Future<Uint8List?> photoOf(PersonView p, PhotoKind k) async => null;
  @override
  Future<PersonView> person(String u, {String? expectedFingerprint}) =>
      throw _no();
  @override
  Future<void> trustKeys(String u, String f) => throw _no();
  @override
  String? get mySafetyWords => null;
  @override
  Future<FollowerKeys> syncFollowerKeys() async => const FollowerKeys();
  @override
  Future<List<PersonEntry>> search(String q) => throw _no();
  @override
  Future<Relation> follow(String u) => throw _no();
  @override
  Future<void> unfollow(String u) => throw _no();
  @override
  Future<List<PersonEntry>> followers() => throw _no();
  @override
  Future<List<PersonEntry>> following() => throw _no();
  @override
  Future<List<PersonEntry>> requests() => throw _no();
  @override
  Future<List<PersonEntry>> blocked() => throw _no();
  @override
  Future<void> approve(String u) => throw _no();
  @override
  Future<void> decline(String u) => throw _no();
  @override
  Future<void> removeFollower(String u) => throw _no();
  @override
  Future<void> block(String u) => throw _no();
  @override
  Future<void> unblock(String u) => throw _no();
  @override
  ProfileCode readCode(String text) => throw _no();
  @override
  Future<void> forgetLocalPhotos(String owner) async {}

  @override
  Future<PersonKeys?> keysOf(String username) async => null;
  @override
  Future<void> ensureIdentity() async {}
  @override
  void clear() {}
}

class ServerProfileService extends ProfileService {
  ServerProfileService(
    this._backend,
    this._net,
    this._account,
    this.server, {
    this.ledger,
    this.follows,
  }) {
    follows?.trust = _trustFollowKeys;
  }
  final Backend _backend;
  final AccountTransport _net;
  final AccountService _account;

  /// The ledger on this phone: joined once the identity keys are open.
  final LedgerJoin? ledger;

  /// Follows the server cannot see (plan-d4-follows.md): when set, the follow lists live on
  /// this phone and follower keys go to mailboxes. Null keeps the server's follow list.
  @override
  final PrivateFollows? follows;

  String get _rotateKey => 'follows.rotate:$server:${_account.session?.accountId}';

  /// The list entries of one direction and state, newest first.
  Future<List<FollowEntry>> _local(FollowDirection d, FollowState st) async {
    final list = [
      for (final e in await follows!.entries())
        if (e.direction == d && e.state == st) e,
    ]..sort((a, b) => b.changedMs.compareTo(a.changedMs));
    return list;
  }

  /// Checks someone else's profile photo or cover on this phone (set by AppDeps, the same check
  /// as post photos): true when it looks explicit or cannot be checked. Such a photo is not
  /// shown; the plain figure or pattern takes its place everywhere (safety review 2026-11-17,
  /// H5). Nothing leaves the phone.
  Future<bool> Function(String key, Uint8List bytes)? photoCheck;

  /// Photos left out by [photoCheck], by key, so each is checked once per app run.
  final _hiddenPhotos = <String>{};

  final _people = <String, PersonEntry>{};
  final _peopleAt = <String, int>{};

  /// A list row for someone on this phone's list: their profile, fetched once per run.
  Future<PersonEntry> _row(FollowEntry e) async {
    final known = _people[e.username];
    final at = _peopleAt[e.username] ?? 0;
    if (known != null && DateTime.now().millisecondsSinceEpoch - at < 5 * 60 * 1000) {
      return PersonEntry(
        username: known.username,
        displayName: known.displayName,
        isPublic: known.isPublic,
        sinceMs: e.changedMs,
        hasAvatar: known.hasAvatar,
        photoRev: known.photoRev,
      );
    }
    // Read without sign-in, so going through your lists does not hand the server your lists.
    final f = follows!;
    final got = await f.profileOf(e.username);
    final b = got ?? const <String, dynamic>{};
    // A private profile's photo is locked for its approved followers: shown here only when you
    // follow them (the photo loader opens it with their follower key).
    final locked = b['locked'] is Map ? b['locked'] as Map : const {};
    final lockedAvatar = (locked['avatar_epoch'] as num?)?.toInt() ?? 0;
    final iFollow = lockedAvatar > 0 &&
        (await f.entryOf(FollowDirection.following, e.accountId))?.state == FollowState.accepted;
    final row = PersonEntry(
      username: e.username,
      displayName: safeText(b['display_name'] as String?, max: 40),
      isPublic: b['public'] == true,
      sinceMs: e.changedMs,
      hasAvatar: b['has_avatar'] == true || iFollow,
      photoRev: iFollow
          ? (locked['photo_rev'] as num?)?.toInt() ?? 0
          : (b['photo_rev'] as num?)?.toInt() ?? 0,
    );
    // A failed lookup is tried again next time, not kept as a blank row.
    if (got != null) {
      _people[e.username] = row;
      _peopleAt[e.username] = DateTime.now().millisecondsSinceEpoch;
    }
    return row;
  }

  Future<List<PersonEntry>> _rows(FollowDirection d, FollowState st) async {
    final local = await _local(d, st);
    final rows = await Future.wait([for (final e in local) _row(e)]);
    // Someone whose account is gone (deleted) leaves your lists on this phone too.
    final f = follows!;
    final out = <PersonEntry>[];
    for (var i = 0; i < local.length; i++) {
      if (f.gone.contains(local[i].username)) {
        try {
          await f.forget(local[i].accountId, local[i].username);
        } on BackendError catch (e) {
          AppLog.add('follow list', e);
        }
        _people.remove(local[i].username);
        continue;
      }
      out.add(rows[i]);
    }
    return out;
  }

  Future<FollowEntry?> _localByName(FollowDirection d, String username) async {
    for (final e in await follows!.entries()) {
      if (e.direction == d && e.username == username) return e;
    }
    return null;
  }

  String get _movedKey => 'follows.moved:$server:${_account.session?.accountId}';

  /// Once per account on this phone: the server's old follow lists come over to the phone.
  Future<void> _moveOver(PrivateFollows f, AccountSession s) async {
    final prefs = await _backend.prefsGet();
    if (prefs[_movedKey] == '1') {
      f.moved = true;
      return;
    }
    // A list that cannot be read means trying again on the next refresh. Someone on the old
    // lists who has no keys yet (an older app) cannot be moved now: their follow keeps working
    // the old way, and the move is not held up for them.
    Future<List<(String, String, int)>?> old(String which) async {
      final r = await _call('GET', '/v1/$which');
      if (r.status != 200) return null;
      final out = <(String, String, int)>[];
      for (final p in (r.body['people'] as List? ?? const []).cast<Map<String, dynamic>>()) {
        final u = p['username'];
        if (u is! String) continue;
        // The old lists name people, not accounts: the account comes with their keys.
        try {
          final k = await f.keysOf(s, u);
          out.add((u, k.accountId, (p['since_ms'] as num?)?.toInt() ?? 0));
        } on FollowProblem catch (e) {
          AppLog.add('move-over', e);
        }
      }
      return out;
    }

    final all = await f.moveOver(s, old: old);
    if (all) {
      await _backend.prefsSet(_movedKey, '1');
      f.moved = true;
    }
  }

  /// Takes someone off any live share of yours at once.
  Future<void> _dropViewer(String username) async {
    try {
      await _call('DELETE', '/v1/live/viewers/${Uri.encodeComponent(username)}');
    } on ProfileException catch (e) {
      AppLog.add('live viewer', e);
    }
  }

  String _counted = '';

  /// Your profile's counts come from the list on this phone now; sent when they change.
  /// Shows your own counts from this phone's list at once, and returns them.
  Future<(int, int, int)> _showLocalCounts(PrivateFollows f) async {
    var followers = 0, following = 0, requests = 0;
    for (final e in await f.entries()) {
      if (e.direction == FollowDirection.follower) {
        if (e.state == FollowState.accepted) followers++;
        if (e.state == FollowState.requested) requests++;
      } else if (e.state == FollowState.accepted) {
        following++;
      }
    }
    final mine = _mine;
    if (mine != null &&
        (mine.followers, mine.following, mine.requests) != (followers, following, requests)) {
      _set(mine.withCounts(followers, following, requests));
    }
    return (followers, following, requests);
  }

  Future<void> _reportCounts(PrivateFollows f) async {
    final (followers, following, requests) = await _showLocalCounts(f);
    final key = '$followers/$following/$requests';
    if (key == _counted) return;
    final r = await _call(
      'PUT',
      '/v1/profile/counts',
      body: {'followers': followers, 'following': following, 'requests': requests},
    );
    if (r.status == 204) _counted = key;
  }

  /// Reads the inbox, hands the newest key to approved followers, and collects keys from the
  /// people you follow: what keeps follows working without the server's list.
  Future<void>? _followsRun;

  /// One pass at a time: two at once could each start a new follower key and overwrite the
  /// other's on this phone.
  Future<void> _keepFollowsGoing() =>
      _followsRun ??= _followsPass().whenComplete(() => _followsRun = null);

  Future<void> _followsPass() async {
    final f = follows;
    final s = _account.session;
    if (f == null || s == null || _myFingerprint == null) return;
    try {
      await _moveOver(f, s);
      await f.readInbox(
        s,
        imPublic: _mine?.isPublic ?? false,
        approve: (_) async {},
        unfollowed: _dropViewer,
      );
      await f.handOverMissing(s);
      await syncFollowerKeys();
      await f.collect(s);
      await _reportCounts(f);
    } on FollowProblem catch (e) {
      AppLog.add('follows', e);
    } on ProfileException catch (e) {
      AppLog.add('follows', e);
    } on BackendError catch (e) {
      AppLog.add('follows', e);
    } on AccountException catch (e) {
      AppLog.add('follows', e);
    }
  }

  @override
  final String server;

  MyProfile? _mine;
  final _photos = <String, Uint8List>{};

  @override
  bool get available => true;
  @override
  MyProfile? get mine => _mine;
  @override
  String? get myCode {
    final s = _account.session;
    return s == null
        ? null
        : profileCodeFor(s.username, server, fingerprint: _myFingerprint);
  }

  String? _myFingerprint;
  String? _myWords;

  @override
  String? get mySafetyWords => _myWords;

  String get _owner => _account.session?.accountId ?? '';

  // ---- calling the server ----

  Future<ServerReply> _call(
    String method,
    String path, {
    Map<String, Object?>? body,
  }) async {
    final s = _account.session;
    if (s == null) {
      throw ProfileException(
        ProfileProblem.signedOut,
        'Sign in to use profiles.',
      );
    }
    ServerReply r;
    try {
      r = await _net.send(method, path, body: body, token: s.token);
      // Renewed quietly with the device key: asked once more with the new sign-in.
      if (r.status == 401 && await _account.endExpiredSession(failedToken: s.token)) {
        final t = _account.session?.token;
        if (t != null) r = await _net.send(method, path, body: body, token: t);
      }
    } on AccountException catch (e) {
      throw ProfileException(ProfileProblem.offline, e.message);
    }
    if (r.status == 401) {
      await _account.endExpiredSession(failedToken: _account.session?.token);
      throw ProfileException(
        ProfileProblem.signedOut,
        'You were signed out. Sign in again.',
      );
    }
    if (r.kept) throw ProfileException(ProfileProblem.other, stillCopying);
    return r;
  }

  ProfileException _failed(ServerReply r, {String what = 'profile'}) {
    switch (r.status) {
      case 404:
        return ProfileException(
          ProfileProblem.notFound,
          what == 'photo'
              ? 'There is no such picture.'
              : 'That profile is not available.',
        );
      case 429:
        final wait = r.retryAfterS;
        return ProfileException(
          ProfileProblem.tooMany,
          wait == null
              ? 'Too many tries. Wait a moment and try again.'
              : 'Too many tries. Try again in $wait seconds.',
        );
      case 409 || 413 || 422:
        return ProfileException(
          ProfileProblem.photoRefused,
          r.status == 409
              ? 'The server did not take that picture just now. It is kept on this phone and sent again.'
              : 'The server did not accept that picture.',
        );
      default:
        return ProfileException(
          ProfileProblem.other,
          'The server could not do that (${r.status}). Try again later.',
        );
    }
  }

  Future<Map<String, dynamic>> _ok(
    String method,
    String path, {
    Map<String, Object?>? body,
    String what = 'profile',
  }) async {
    final r = await _call(method, path, body: body);
    if (r.status != 200) throw _failed(r, what: what);
    return r.body;
  }

  Future<void> _done(String method, String path) async {
    final r = await _call(method, path);
    if (r.status != 204 && r.status != 200) throw _failed(r);
  }

  Future<List<PersonEntry>> _list(String path) async {
    final b = await _ok('GET', path);
    final people = b['people'];
    if (people is! List) {
      throw ProfileException(
        ProfileProblem.other,
        'The server sent something Waypoint did not expect.',
      );
    }
    return [
      for (final p in people.cast<Map<String, dynamic>>())
        PersonEntry.fromJson(p),
    ];
  }

  // ---- your own profile ----

  void _set(MyProfile p) {
    _mine = p;
    notifyListeners();
  }

  /// The purpose a private bio is sealed for (core/src/own.rs).
  static const _bioPurpose = 'profile-bio';

  /// Reads the server's answer about your profile. A private profile's bio comes sealed with this
  /// account's own key (security audit H1): it is opened here, never on the server.
  Future<MyProfile> _readMine(Map<String, dynamic> j) async {
    final p = MyProfile.fromJson(j);
    final sealed = j['bio_sealed'];
    if (p.isPublic || sealed is! String || sealed.isEmpty) return p;
    final s = _account.session;
    if (s == null) return p;
    try {
      final opened = await _backend.accountStep('account_own_open', {
        'account_id': s.accountId,
        'purpose': _bioPurpose,
        'sealed': sealed,
      });
      return p.withBio(
        safeText(
          utf8.decode(base64Decode(opened['body'] as String)),
          max: 200,
          multiline: true,
        ),
      );
    } on BackendError catch (e) {
      AppLog.add('private bio', e);
      return p;
    }
  }

  /// Seals a private profile's bio so only this account's devices can read it.
  Future<String> _sealBio(String bio) async {
    final s = _account.session;
    if (s == null) {
      throw ProfileException(ProfileProblem.signedOut, 'Sign in first.');
    }
    try {
      final r = await _backend.accountStep('account_own_seal', {
        'account_id': s.accountId,
        'purpose': _bioPurpose,
        'body': base64Encode(utf8.encode(bio)),
      });
      return r['sealed'] as String;
    } on BackendError catch (e) {
      AppLog.add('private bio', e);
      throw ProfileException(
        ProfileProblem.other,
        'Your bio could not be locked on this phone. Enter your password again, then save.',
      );
    }
  }

  @override
  Future<MyProfile?> refresh() async {
    if (_account.session == null) {
      clear();
      return null;
    }
    final raw = await _ok('GET', '/v1/profile');
    final p = await _readMine(raw);
    _set(p);
    // The server no longer sees your follow list: your counts come from this phone, at once.
    final lf = follows;
    if (lf != null) await _showLocalCounts(lf);
    // A private bio an older app sent readable is locked now (security audit H1).
    final legacy = raw['bio'];
    if (!p.isPublic && legacy is String && legacy.isNotEmpty) {
      try {
        await save(
          displayName: p.displayName,
          bio: legacy,
          isPublic: false,
          findable: p.findable,
        );
      } on ProfileException catch (e) {
        AppLog.add('private bio', e);
      }
    }
    await _sendMissingPhotos(p);
    await _ensureIdentity();
    if (follows != null) {
      await _keepFollowsGoing();
      return _mine;
    }
    try {
      await syncFollowerKeys();
    } on ProfileException catch (e) {
      AppLog.add('follower keys', e);
    } on BackendError catch (e) {
      AppLog.add('follower keys', e);
    }
    return _mine;
  }

  @override
  Future<FollowerKeys> syncFollowerKeys() async {
    final s = _account.session;
    if (s == null || _myFingerprint == null) return const FollowerKeys();
    final status = await _ok('GET', '/v1/audience');
    final epochValue = status['epoch'];
    if (epochValue is! num || status['missing'] is! List) {
      throw ProfileException(
        ProfileProblem.other,
        'The server sent something Waypoint did not expect.',
      );
    }
    final epoch = epochValue.toInt();
    final scope = 'followers/${s.accountId}';
    final f = follows;
    if (f != null) return _syncMailboxKeys(f, s, epoch, scope);
    final rotate = status['needs_rotation'] == true || epoch == 0;
    if (rotate) {
      final next = epoch + 1;
      final everyone = [
        s.username,
        for (final f in await followers()) f.username,
      ];
      await _backend.accountStep('account_group_new', {
        'scope': scope,
        'epoch': next,
      });
      final sealed = await _sealTo(scope, next, everyone);
      if (!sealed.names.contains(s.username)) {
        throw ProfileException(
          ProfileProblem.other,
          'Your own keys could not be used.',
        );
      }
      final r = await _call(
        'POST',
        '/v1/audience/epochs',
        body: {'epoch': next, 'envelopes': sealed.envelopes},
      );
      // 409: another of your devices made this epoch first; the next refresh catches up.
      if (r.status != 201 && r.status != 409) throw _failed(r);
      return FollowerKeys(
        epoch: next,
        sealedFor: sealed.names,
        leftOut: sealed.leftOut,
      );
    }
    final missing = (status['missing'] as List).cast<String>();
    if (missing.isEmpty) return FollowerKeys(epoch: epoch);
    await _openOwnFollowerKey(scope, epoch);
    final sealed = await _sealTo(scope, epoch, missing);
    if (sealed.envelopes.isNotEmpty) {
      final r = await _call(
        'PUT',
        '/v1/audience/epochs/$epoch/keys',
        body: {'envelopes': sealed.envelopes},
      );
      if (r.status != 204 && r.status != 409) throw _failed(r);
    }
    return FollowerKeys(
      epoch: epoch,
      sealedFor: sealed.names,
      leftOut: sealed.leftOut,
    );
  }

  /// The follower key with mailboxes (plan-d4-follows.md): a new epoch when there is none or a
  /// follower was removed, sealed on the server only to this account's own devices; then every
  /// approved follower's mailbox gets it, and the feed token is published.
  Future<FollowerKeys> _syncMailboxKeys(
    PrivateFollows f,
    AccountSession s,
    int epoch,
    String scope,
  ) async {
    var current = epoch;
    String? flag;
    try {
      flag = (await _backend.prefsGet())[_rotateKey];
    } on BackendError catch (e) {
      AppLog.add('follower keys', e);
    }
    if (current == 0 || flag == '1') {
      // A 409: another of your devices made that epoch first, perhaps before it knew a follower
      // was removed here, and may have handed it to them. So a newer one is made past it, and
      // the flag stays until this phone's own new key is in (full review 2026-11-17).
      var made = false;
      for (var tries = 0; tries < 3 && !made; tries++) {
        final next = current + 1;
        await _backend.accountStep('account_group_new', {'scope': scope, 'epoch': next});
        final mine = await _sealTo(scope, next, [s.username]);
        if (!mine.names.contains(s.username)) {
          throw ProfileException(ProfileProblem.other, 'Your own keys could not be used.');
        }
        final r = await _call(
          'POST',
          '/v1/audience/epochs',
          body: {'epoch': next, 'envelopes': mine.envelopes},
        );
        if (r.status == 201) {
          current = next;
          made = true;
        } else if (r.status == 409) {
          final now = (await _ok('GET', '/v1/audience'))['epoch'];
          current = now is num && now.toInt() > next ? now.toInt() : next;
        } else {
          throw _failed(r);
        }
      }
      if (made) {
        try {
          await _backend.prefsSet(_rotateKey, '');
        } on BackendError catch (e) {
          AppLog.add('follower keys', e);
        }
      }
    }
    if (current == 0) return const FollowerKeys();
    try {
      await _openOwnFollowerKey(scope, current);
    } on BackendError catch (e) {
      if (e.detail != 'envelope_not_signed' && e.detail != 'envelope_unreadable') rethrow;
      AppLog.add('follower keys', 'own key unreadable, starting a new one');
      final next = current + 1;
      await _backend.accountStep('account_group_new', {'scope': scope, 'epoch': next});
      final mine = await _sealTo(scope, next, [s.username]);
      final r = await _call(
        'POST',
        '/v1/audience/epochs',
        body: {'epoch': next, 'envelopes': mine.envelopes},
      );
      if (r.status != 201) throw _failed(r);
      current = next;
    }
    await _lockProfile(scope, current);
    final sent = <String>[];
    await f.serve(s, current, seal: (keys) async {
      final sealed = await _sealTo(scope, current, [for (final k in keys) k.username]);
      sent.addAll(sealed.names);
      return {
        for (final e in sealed.envelopes)
          e['username'] as String: e['envelope'] as String,
      };
    });
    return FollowerKeys(epoch: current, sealedFor: sent);
  }

  /// Photos changed on this phone since they were last locked for followers.
  final _relock = <PhotoKind>{};

  /// A private profile's photos and bio, sealed for approved followers with the follower key of
  /// [epoch] and sent when the server's copy is older (a new key after someone left) or missing.
  /// Plain copies never leave the phone. Failures are logged; the next pass tries again.
  Future<void> _lockProfile(String scope, int epoch) async {
    final p = _mine;
    if (p == null || p.isPublic) return;
    try {
      for (final kind in PhotoKind.values) {
        final have = kind == PhotoKind.avatar ? p.avatarEpoch : p.coverEpoch;
        if (have == epoch && !_relock.contains(kind)) continue;
        final local = await myPhoto(kind);
        if (local == null) continue;
        final sealed = await _backend.accountStep('account_content_seal', {
          'scope': scope,
          'epoch': epoch,
          'item': 'profile/${kind.name}',
          'body': base64Encode(local),
        });
        _set(await _readMine(await _ok(
          'PUT',
          '/v1/profile/photo/${kind.name}',
          body: {'data': sealed['sealed'], 'epoch': epoch},
          what: 'photo',
        )));
        _relock.remove(kind);
      }
      final mine = _mine;
      if (mine != null && mine.bio.isNotEmpty && mine.bioLockedEpoch != epoch) {
        final sealed = await _backend.accountStep('account_content_seal', {
          'scope': scope,
          'epoch': epoch,
          'item': 'profile/bio',
          'body': base64Encode(utf8.encode(mine.bio)),
        });
        final bio = mine.bio;
        final next = await _readMine(await _ok(
          'PUT',
          '/v1/profile/locked-bio',
          body: {'data': sealed['sealed'], 'epoch': epoch},
        ));
        // The server's answer does not carry the private bio: keep the one opened here.
        _set(next.withBio(bio));
      }
      final shown = (await _backend.prefsGet())[medalsPref];
      final now = _mine;
      if (shown != null && now != null && (now.medalsLockedEpoch != epoch || _relockMedals)) {
        final none = (jsonDecode(shown) as List).isEmpty;
        if (!none || now.medalsLockedEpoch != 0) {
          final data = none
              ? ''
              : (await _backend.accountStep('account_content_seal', {
                  'scope': scope,
                  'epoch': epoch,
                  'item': 'profile/medals',
                  'body': base64Encode(utf8.encode(shown)),
                }))['sealed'];
          final next = await _readMine(
            await _ok('PUT', '/v1/profile/locked-medals', body: {'data': data, 'epoch': epoch}, what: 'medals'),
          );
          _set(next.withBio(now.bio));
        }
        _relockMedals = false;
      }
    } on ProfileException catch (e) {
      AppLog.add('locked profile', e);
    } on BackendError catch (e) {
      AppLog.add('locked profile', e);
    }
  }

  /// Opens a private profile's sealed part with its owner's follower key, collecting the key from
  /// the mailbox once if this phone does not have it yet. Null when it cannot be opened.
  Future<Uint8List?> _openLocked(String username, int epoch, String item, String sealed) async {
    final f = follows;
    final s = _account.session;
    if (f == null || s == null || epoch < 1) return null;
    try {
      final owner = (await f.keysOf(s, username)).accountId;
      Future<Map<String, dynamic>> open() => _backend.accountStep('account_content_open', {
        'scope': 'followers/$owner',
        'epoch': epoch,
        'item': item,
        'sealed': sealed,
      });
      Map<String, dynamic> r;
      try {
        r = await open();
      } on BackendError {
        await f.collect(s, only: owner);
        r = await open();
      }
      return base64Decode(r['body'] as String);
    } on Object catch (e) {
      AppLog.add('locked profile open', e);
      return null;
    }
  }

  /// Opens this account's own envelope for an epoch (made by this or another of its devices).
  Future<void> _openOwnFollowerKey(String scope, int epoch) async {
    final s = _account.session!;
    final has = await _backend.accountStep('account_group_has', {
      'scope': scope,
      'epoch': epoch,
    });
    if (has['has'] == true) return;
    final mine = await _ok(
      'GET',
      '/v1/people/${Uri.encodeComponent(s.username)}/audience-keys',
    );
    await _ensureIdentity();
    final envelope = (mine['keys'] as List)
        .cast<Map<String, dynamic>>()
        .where((k) => (k['epoch'] as num).toInt() == epoch)
        .firstOrNull;
    if (envelope == null) {
      throw ProfileException(
        ProfileProblem.other,
        'Your own follower key is missing.',
      );
    }
    // From this account, so the core checks it against this phone's own keys.
    await _backend.accountStep('account_group_open', {
      'scope': scope,
      'epoch': epoch,
      'account_id': s.accountId,
      'sender_account_id': s.accountId,
      'envelope': envelope['envelope'],
    });
  }

  /// Seals the scope's key for each named person whose keys check out: their published keys
  /// and claim, and the keys this phone remembers for them (a change is left out, not trusted).
  Future<
    ({
      List<Map<String, Object?>> envelopes,
      List<String> names,
      List<String> leftOut,
    })
  >
  _sealTo(String scope, int epoch, List<String> usernames) async {
    final s = _account.session!;
    final recipients = <Map<String, Object?>>[];
    final leftOut = <String>[];
    for (final u in usernames) {
      if (u == s.username) {
        final me = await _myKeys(s);
        if (me == null) {
          leftOut.add(u);
          continue;
        }
        recipients.add({
          'username': u,
          'account_id': s.accountId,
          'public': me.public,
          'claim': me.claim,
        });
        continue;
      }
      final r = await _call(
        'GET',
        '/v1/people/${Uri.encodeComponent(u)}/identity',
      );
      if (r.status == 404) continue; // no keys yet: sealed once they have some
      if (r.status != 200) throw _failed(r);
      final check = await _checkKeys(u, r.body, null);
      if (check.$1 != KeyCheck.firstSeen && check.$1 != KeyCheck.same) {
        leftOut.add(u);
        continue;
      }
      recipients.add({
        'username': u,
        'account_id': r.body['account_id'],
        'public': r.body['public'],
        'claim': r.body['claim'],
      });
    }
    if (recipients.isEmpty) {
      return (
        envelopes: <Map<String, Object?>>[],
        names: <String>[],
        leftOut: leftOut,
      );
    }
    final sealed = await _backend.accountStep('account_group_seal', {
      'scope': scope,
      'epoch': epoch,
      'account_id': s.accountId,
      'recipients': recipients,
    });
    final envelopes = (sealed['envelopes'] as List)
        .cast<Map<String, dynamic>>();
    leftOut.addAll((sealed['refused'] as List).cast<String>());
    return (
      envelopes: [for (final e in envelopes) Map<String, Object?>.from(e)],
      names: [for (final e in envelopes) e['username'] as String],
      leftOut: leftOut,
    );
  }

  /// Checks someone's published keys against their claim and what this phone remembers.
  Future<(KeyCheck, String?, String?)> _checkKeys(
    String username,
    Map<String, dynamic> identity,
    String? expectedFingerprint,
  ) async {
    final String fp;
    final String words;
    try {
      final checked = await _backend.accountStep('account_identity_check', {
        'public': identity['public'],
        'claim': identity['claim'],
        'account_id': identity['account_id'],
        'username': username,
      });
      fp = checked['fingerprint'] as String;
      words = checked['words'] as String;
    } on BackendError catch (e) {
      AppLog.add('identity check', e);
      return (KeyCheck.invalid, null, null);
    }
    // The ledger is asked first, so keys it contradicts are never remembered.
    final inLedger = await _inLedger(username, identity, fp);
    if ((inLedger == 'mismatch' || inLedger == 'deleted') && expectedFingerprint != fp) {
      // Only a code scanned from their own screen outweighs the ledger.
      AppLog.add('ledger keys', "someone's published keys are not the ones in the ledger");
      return (KeyCheck.invalid, words, fp);
    }
    final pinned = await _pinned(username);
    final KeyCheck check;
    if (expectedFingerprint != null) {
      // A code scanned from their screen is the strongest proof there is.
      check = expectedFingerprint == fp
          ? KeyCheck.matchesCode
          : KeyCheck.codeMismatch;
      if (check == KeyCheck.matchesCode && pinned != fp) {
        await _pin(username, fp);
      }
    } else if (pinned == null && inLedger == 'reset') {
      // Keys from a reset by credential, which one node can sign alone: shown as changed, so
      // the member compares codes or chooses to trust them (full review 2026-11-17).
      check = KeyCheck.changed;
    } else if (pinned == null) {
      check = KeyCheck.firstSeen;
      // Remembered only once the ledger has been asked (or there is none to ask): keys first
      // seen while it could not be reached are looked at again next time.
      if (inLedger != 'unknown') await _pin(username, fp);
    } else {
      check = pinned == fp ? KeyCheck.same : KeyCheck.changed;
    }
    return (check, words, fp);
  }

  /// What the ledger said about keys this phone checked, while the app runs: by username and
  /// fingerprint, so a person's keys are looked up once and new keys are looked up again.
  final _ledgerSaid = <String, String>{};

  /// Someone's keys against the ledger (see [LedgerJoin.checkOther]). "mismatch" or "deleted"
  /// makes the keys untrusted, with the warning a bad claim already gets; "absent" (an account
  /// from before the ledger) and "none" (no ledger to ask) leave the other checks to decide;
  /// "unknown" (offline, slow) does too, but the keys are not remembered until it is known.
  Future<String> _inLedger(String username, Map<String, dynamic> identity, String fp) async {
    final l = ledger;
    final s = _account.session;
    final id = identity['account_id'];
    final public = identity['public'];
    // No ledger to ask (a server without one, or signed out): the other checks decide alone.
    if (l == null || s == null) return 'none';
    if (id is! String || public is! String) return 'unknown';
    final key = '$username|$fp';
    final said = _ledgerSaid[key];
    if (said != null) return said;
    final status = await l
        .checkOther(s, username: username, accountId: id, public: public)
        .timeout(const Duration(seconds: 8), onTimeout: () => 'unknown');
    if (status != 'unknown') _ledgerSaid[key] = status;
    return status;
  }

  @override
  Future<void> ensureIdentity() => _ensureIdentity();

  /// Makes this account's identity keys the first time, or opens the ones another device made.
  /// Needs the master key; until it is open the profile code stays at version 1.
  /// The key setup under way, so two callers at once (a new account's first refresh and its
  /// first sync) share one: two would each make keys, and the phone could end up holding keys
  /// the server refused.
  Future<void>? _identityRun;

  Future<void> _ensureIdentity() {
    final s = _account.session;
    if (s == null || !_account.canSync || _myFingerprint != null) return Future.value();
    return _identityRun ??= _makeOrOpenIdentity(s).whenComplete(() => _identityRun = null);
  }

  Future<void> _makeOrOpenIdentity(AccountSession s) async {
    try {
      final r = await _call('GET', '/v1/me/identity');
      Map<String, dynamic> keys;
      if (r.status == 404) {
        keys = await _backend.accountStep('account_identity_create', {
          'account_id': s.accountId,
          'username': s.username,
        });
        final put = await _call(
          'PUT',
          '/v1/me/identity',
          body: {
            'public': keys['public'],
            'claim': keys['claim'],
            'sealed': keys['sealed'],
          },
        );
        if (put.status == 409) {
          // Another device published first: use those keys, never the ones just made.
          final again = await _ok('GET', '/v1/me/identity');
          keys = await _backend.accountStep('account_identity_open', {
            'account_id': s.accountId,
            'sealed': again['sealed'],
            'public': again['public'],
          });
        } else if (put.status != 201 && put.status != 200) {
          throw _failed(put);
        }
      } else if (r.status == 200) {
        keys = await _backend.accountStep('account_identity_open', {
          'account_id': s.accountId,
          'sealed': r.body['sealed'],
          'public': r.body['public'],
        });
      } else {
        throw _failed(r);
      }
      _myFingerprint = keys['fingerprint'] as String?;
      _myWords = keys['words'] as String?;
      notifyListeners();
      // In the background: it never holds up the profile, and only logs what goes wrong.
      final l = ledger;
      if (l != null) {
        unawaited(l.run(s, fresh: _account.freshSignIn));
      }
    } on BackendError catch (e) {
      AppLog.add('identity keys', e);
    } on ProfileException catch (e) {
      AppLog.add('identity keys', e);
    }
  }

  @override
  Future<MyProfile> save({
    required String displayName,
    required String bio,
    required bool isPublic,
    required bool findable,
  }) async {
    // A public bio is public text. A private one goes only sealed, so the server never holds it
    // readable ("" removes it).
    final p = await _readMine(
      await _ok(
        'PUT',
        '/v1/profile',
        body: {
          'display_name': displayName,
          'bio': isPublic ? bio : '',
          if (!isPublic) 'bio_sealed': bio.isEmpty ? '' : await _sealBio(bio),
          'public': isPublic,
          'findable': findable,
        },
      ),
    );
    final switched = _mine?.isPublic != isPublic;
    _set(p);
    await _sendMissingPhotos(p);
    // The server drops shown medals in the form that no longer fits: send them in the new one.
    if (switched) {
      try {
        await _publishMedals();
      } on ProfileException catch (e) {
        AppLog.add('medals', e);
      }
    }
    return _mine ?? p;
  }

  @override
  Future<void> setBadge(String clubId) async {
    final bio = _mine?.bio ?? '';
    final next = await _readMine(
      await _ok('PUT', '/v1/profile/badge', body: {'club_id': clubId}, what: 'club'),
    );
    _set(next.withBio(bio));
    notifyListeners();
  }

  /// The medals you chose to show (JSON), kept on this phone.
  static const medalsPref = MedalsService.shownPref;

  /// The shown medals changed while private: lock them again on the next follower key pass.
  bool _relockMedals = false;

  @override
  Future<void> showMedals(List<Medal> shown) async {
    await _backend.prefsSet(
      medalsPref,
      jsonEncode([
        // Only the day, not the time of the activity: noon UTC of the local date.
        for (final m in shown)
          if (m.earnedMs != null) {'key': m.key, 'earned_ms': _dayOnly(m.earnedMs!)},
      ]),
    );
    await _publishMedals();
  }

  /// Public: the chosen medals in the clear now. Private: locked on the follower key pass.
  Future<void> _publishMedals() async {
    final p = _mine;
    final text = (await _backend.prefsGet())[medalsPref];
    if (p == null || text == null) return;
    if (p.isPublic) {
      final next = await _readMine(
        await _ok('PUT', '/v1/profile/medals', body: {'shown': jsonDecode(text)}, what: 'medals'),
      );
      _set(next.withBio(p.bio));
    } else if (follows != null) {
      _relockMedals = true;
      unawaited(_keepFollowsGoing());
    }
    notifyListeners();
  }

  /// A public profile shows the photos kept on this phone; send any the server does not have.
  Future<void> _sendMissingPhotos(MyProfile p) async {
    if (!p.isPublic) return;
    for (final kind in PhotoKind.values) {
      final onServer = kind == PhotoKind.avatar ? p.hasAvatar : p.hasCover;
      if (onServer) continue;
      final local = await myPhoto(kind);
      if (local == null) continue;
      try {
        await _upload(kind, local);
      } on ProfileException catch (e) {
        // The picture stays on this phone and goes up the next time the profile is saved.
        AppLog.add('profile photo upload', e);
      }
    }
  }

  Future<void> _upload(PhotoKind kind, Uint8List bytes) async {
    _set(
      await _readMine(
        await _ok(
          'PUT',
          '/v1/profile/photo/${kind.name}',
          body: {'data': base64Encode(bytes)},
          what: 'photo',
        ),
      ),
    );
  }

  @override
  Future<Uint8List?> myPhoto(PhotoKind kind) async {
    final owner = _owner;
    if (owner.isEmpty) return null;
    try {
      return await _backend.profilePhotoLoad(owner, kind.name);
    } on BackendError catch (e) {
      AppLog.add('profile photo read', e);
      return null;
    }
  }

  @override
  Future<bool> choosePhoto(PhotoKind kind, {PhotoCropper? crop}) async {
    final owner = _owner;
    if (owner.isEmpty) {
      throw ProfileException(ProfileProblem.signedOut, 'Sign in first.');
    }
    final Uint8List? bytes;
    try {
      final preview = await _backend.profilePhotoPick(kind.name);
      if (preview == null) return false;
      final cut = crop == null ? PhotoCrop.middle : await crop(preview);
      if (cut == null) return false;
      bytes = await _backend.profilePhotoCrop(preview, kind.name, cut);
      // The same check as a post photo, on this phone. A profile picture is shown beside
      // everything you do, so it cannot be "marked sensitive": choose another (H5).
      final check = photoCheck;
      if (check != null &&
          await check('own/${kind.name}/${DateTime.now().microsecondsSinceEpoch}', bytes)) {
        throw ProfileException(
          ProfileProblem.other,
          'This photo cannot be your picture: this phone found what may be nudity, or could not check it. Choose another.',
        );
      }
      await _backend.profilePhotoStore(owner, kind.name, bytes);
    } on BackendError catch (e) {
      throw ProfileException(ProfileProblem.other, _photoWords(e.detail));
    }
    final p = _mine;
    if (p != null && p.isPublic) {
      await _upload(kind, bytes);
    } else if (p != null && follows != null) {
      // Locked for your followers on the follower key pass, which runs now.
      _relock.add(kind);
      unawaited(_keepFollowsGoing());
    }
    notifyListeners();
    return true;
  }

  String _photoWords(String code) => code.contains('not a picture')
      ? 'That file is not a picture Waypoint can read.'
      : code.contains('too detailed')
      ? 'That picture could not be made small enough. Try another.'
      : 'Waypoint could not use that picture.';

  @override
  Future<void> removePhoto(PhotoKind kind) async {
    final owner = _owner;
    try {
      if (owner.isNotEmpty) await _backend.profilePhotoRemove(owner, kind.name);
    } on BackendError catch (e) {
      throw ProfileException(ProfileProblem.other, e.message);
    }
    final p = _mine;
    if (p != null && (kind == PhotoKind.avatar ? p.hasAvatar : p.hasCover)) {
      _set(
        await _readMine(await _ok('DELETE', '/v1/profile/photo/${kind.name}')),
      );
    } else {
      notifyListeners();
    }
  }

  // ---- other people ----

  @override
  Future<Uint8List?> photoOf(PersonView person, PhotoKind kind) => _photoFor(
    person.username,
    kind == PhotoKind.avatar ? person.hasAvatar : person.hasCover,
    person.photoRev,
    kind,
  );

  @override
  Future<Uint8List?> avatarOf(PersonEntry person) => _photoFor(
    person.username,
    person.hasAvatar,
    person.photoRev,
    PhotoKind.avatar,
  );

  /// A public photo, kept for this app run by its version, so a new photo is fetched once.
  Future<Uint8List?> _photoFor(
    String username,
    bool has,
    int rev,
    PhotoKind kind,
  ) async {
    if (!has) return null;
    final key = '$username/${kind.name}/$rev';
    final cached = _photos[key];
    if (cached != null) return cached;
    if (_hiddenPhotos.contains(key)) return null;
    // Someone else's photo without sign-in, so a list's pictures do not name your lists.
    final f = follows;
    final r = f != null && username != _account.session?.username
        ? await f.photoOf(username, kind.name) ?? const ServerReply(503, {})
        : await _call('GET', '/v1/people/$username/photo/${kind.name}');
    if (r.status == 404) return null;
    if (r.status != 200) throw _failed(r, what: 'photo');
    final epoch = (r.body['epoch'] as num?)?.toInt() ?? 0;
    final Uint8List bytes;
    if (epoch > 0) {
      // A private profile's photo, locked for its followers.
      final opened = await _openLocked(username, epoch, 'profile/${kind.name}', r.body['data'] as String);
      if (opened == null) return null;
      bytes = opened;
    } else {
      bytes = base64Decode(r.body['data'] as String);
    }
    final check = photoCheck;
    if (check != null && username != _account.session?.username && await check(key, bytes)) {
      _hiddenPhotos.add(key);
      return null;
    }
    if (_photos.length > 40) _photos.remove(_photos.keys.first);
    return _photos[key] = bytes;
  }

  /// Display names and pictures seen in the last ten minutes, by username.
  final _faces = <String, (int, (String, Uint8List?, String?))>{};

  @override
  Future<(String, Uint8List?, String?)?> face(String username) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final hit = _faces[username];
    if (hit != null && now - hit.$1 < 10 * 60 * 1000) return hit.$2;
    try {
      final view = PersonView.fromJson(
        await _ok('GET', '/v1/people/${Uri.encodeComponent(username)}'),
      );
      final photo = view.hasAvatar
          ? await photoOf(view, PhotoKind.avatar)
          : null;
      final name = view.displayName.trim();
      final v = (name.isEmpty ? username : name, photo, view.badge?.name);
      if (_faces.length > 200) _faces.remove(_faces.keys.first);
      _faces[username] = (now, v);
      return v;
    } catch (e) {
      AppLog.add('face', e);
      return null;
    }
  }

  @override
  Future<PersonView> person(
    String username, {
    String? expectedFingerprint,
  }) async {
    final path = '/v1/people/${Uri.encodeComponent(username)}';
    var view = PersonView.fromJson(await _ok('GET', path));
    final f = follows;
    if (f != null && view.relation != Relation.self) {
      final out = await _localByName(FollowDirection.following, view.username);
      final inn = await _localByName(FollowDirection.follower, view.username);
      view = view.withRelation(
        switch (out?.state) {
          FollowState.accepted => Relation.following,
          FollowState.requested => Relation.requested,
          null => Relation.none,
        },
        followsYou: inn?.state == FollowState.accepted,
      );
      if (view.relation == Relation.following && !view.isPublic) {
        final bio = view.lockedBio == null
            ? null
            : await _openLocked(view.username, view.lockedBioEpoch, 'profile/bio', view.lockedBio!);
        final medals = view.lockedMedals == null
            ? null
            : await _openLocked(view.username, view.lockedMedalsEpoch, 'profile/medals', view.lockedMedals!);
        view = view
            .opened(
              bio: bio == null ? null : safeText(utf8.decode(bio, allowMalformed: true), max: 200, multiline: true),
              avatar: view.lockedAvatar > 0,
              cover: view.lockedCover > 0,
            )
            .withMedals(medals == null ? null : medalsFrom(_jsonOrNull(utf8.decode(medals, allowMalformed: true))));
      }
    }
    if (view.relation == Relation.self && !view.isPublic) {
      final mine = (await _backend.prefsGet())[medalsPref];
      view = view.withMedals(mine == null ? null : medalsFrom(_jsonOrNull(mine)));
    }
    final r = await _call('GET', '$path/identity');
    if (r.status == 404) {
      // No keys yet. A code that promised keys does not match.
      return expectedFingerprint == null
          ? view
          : view.withKeys(KeyCheck.codeMismatch);
    }
    if (r.status != 200) throw _failed(r);
    final (check, words, fp) = await _checkKeys(
      view.username,
      r.body,
      expectedFingerprint,
    );
    return view.withKeys(check, words: words, fingerprint: fp);
  }

  String _pinKey(String username) => 'keys:$server:$username';

  Future<String?> _pinned(String username) async {
    try {
      return (await _backend.prefsGet())[_pinKey(username)];
    } on BackendError catch (e) {
      AppLog.add('remembered keys', e);
      return null;
    }
  }

  Future<void> _pin(String username, String fingerprint) async {
    try {
      await _backend.prefsSet(_pinKey(username), fingerprint);
    } on BackendError catch (e) {
      AppLog.add('remember keys', e);
    }
  }

  @override
  Future<void> trustKeys(String username, String fingerprint) async {
    await _pin(username, fingerprint);
    _keys.remove(username);
  }

  final _keys = <String, PersonKeys>{};

  /// Whether keys fetched for a private follow pass the pins and the ledger.
  Future<bool> _trustFollowKeys(PublishedKeys k) async {
    final (check, _, _) = await _checkKeys(k.username, {
      'public': k.public,
      'claim': k.claim,
      'account_id': k.accountId,
    }, null);
    return PersonKeys(
      username: k.username,
      accountId: k.accountId,
      public: k.public,
      claim: k.claim,
      check: check,
    ).trusted;
  }

  /// Your own keys, from the identity opened on this phone with your master key. Never from the
  /// server: it could name any keys as yours and be sent everything you seal to yourself
  /// (review 2026-12-01, core 1). Null while they cannot be opened.
  Future<PersonKeys?> _myKeys(AccountSession s) async {
    await _ensureIdentity();
    try {
      final r = await _backend.accountStep('account_identity_mine', {
        'account_id': s.accountId,
        'username': s.username,
      });
      return PersonKeys(
        username: s.username,
        accountId: s.accountId,
        public: r['public'] as String,
        claim: r['claim'] as String,
        check: KeyCheck.same,
      );
    } on BackendError catch (e) {
      AppLog.add('own keys', e);
      return null;
    }
  }

  @override
  Future<PersonKeys?> keysOf(String username) async {
    final s = _account.session;
    if (s == null) return null;
    final known = _keys[username];
    if (known != null) return known;
    if (username == s.username) {
      final mine = await _myKeys(s);
      return mine == null ? null : _keys[username] = mine;
    }
    final f = follows;
    final ServerReply r;
    if (f != null) {
      // Without sign-in (and kept for the run), so looking up the people in your Feed and
      // lists does not tell the server who you follow.
      try {
        final k = await f.keysOf(s, username);
        r = ServerReply(200, {'public': k.public, 'claim': k.claim, 'account_id': k.accountId});
      } on FollowProblem {
        return null;
      } on AccountException catch (e) {
        throw ProfileException(ProfileProblem.offline, e.message);
      }
    } else {
      r = await _call('GET', '/v1/people/${Uri.encodeComponent(username)}/identity');
    }
    if (r.status == 404) return null;
    if (r.status != 200) throw _failed(r);
    final (check, _, _) = await _checkKeys(username, r.body, null);
    return _keys[username] = PersonKeys(
      username: username,
      accountId: r.body['account_id'] as String,
      public: r.body['public'] as String,
      claim: r.body['claim'] as String? ?? '',
      check: check,
    );
  }

  @override
  Future<List<PersonEntry>> search(String query) =>
      _list('/v1/search?q=${Uri.encodeQueryComponent(query.trim())}');

  @override
  Future<Relation> follow(String username) async {
    final f = follows;
    final s = _account.session;
    if (f != null && s != null) {
      await _ensureIdentity();
      try {
        final keys = await f.keysOf(s, username);
        final view = await f.profileOf(username) ??
            await _ok('GET', '/v1/people/${Uri.encodeComponent(username)}');
        final st = await f.ask(s, keys, theyArePublic: view['public'] == true);
        await _showLocalCounts(f);
        return st == FollowState.accepted ? Relation.following : Relation.requested;
      } on FollowProblem catch (e) {
        throw ProfileException(ProfileProblem.other, e.message);
      }
    }
    final b = await _ok('POST', '/v1/follow/${Uri.encodeComponent(username)}');
    return b['state'] == 'following' ? Relation.following : Relation.requested;
  }

  @override
  Future<void> unfollow(String u) async {
    final f = follows;
    final s = _account.session;
    if (f != null && s != null) {
      await _ensureIdentity();
      try {
        await f.leave(s, await f.keysOf(s, u));
      } on FollowProblem catch (e) {
        throw ProfileException(ProfileProblem.other, e.message);
      }
      await _dropViewer(u);
      await _showLocalCounts(f);
      return;
    }
    await _done('DELETE', '/v1/follow/${Uri.encodeComponent(u)}');
  }

  @override
  Future<List<PersonEntry>> followers() => follows != null
      ? _rows(FollowDirection.follower, FollowState.accepted)
      : _list('/v1/followers');
  @override
  Future<List<PersonEntry>> following() => follows != null
      ? _rows(FollowDirection.following, FollowState.accepted)
      : _list('/v1/following');
  @override
  Future<List<PersonEntry>> requests() => follows != null
      ? _rows(FollowDirection.follower, FollowState.requested)
      : _list('/v1/requests');
  @override
  Future<List<PersonEntry>> blocked() => _list('/v1/blocks');

  Future<void> _then(Future<void> call) async {
    await call;
    final f = follows;
    if (f != null) await _showLocalCounts(f);
    // The counts on your own profile changed.
    unawaited(
      refresh().then<void>(
        (_) {},
        onError: (Object e) => AppLog.add('profile refresh', e),
      ),
    );
  }

  @override
  Future<Map<String, Relation>> myFollows() async {
    final f = follows;
    if (f == null) return super.myFollows();
    return {
      for (final e in await f.entries())
        if (e.direction == FollowDirection.following)
          e.username: e.state == FollowState.accepted ? Relation.following : Relation.requested,
    };
  }

  @override
  Future<void> approve(String u) async {
    final f = follows;
    if (f != null) {
      final e = await _localByName(FollowDirection.follower, u);
      if (e == null) return;
      await f.setState(e, 'accepted');
      // A request from before the move has no mailbox yet: one is handed over first.
      if (e.mailbox.isEmpty) {
        final s = _account.session!;
        try {
          await f.giveMailbox(s, FollowEntry(
            direction: e.direction,
            accountId: e.accountId,
            username: e.username,
            mailbox: '',
            state: FollowState.accepted,
            changedMs: e.changedMs,
          ));
        } on FollowProblem catch (err) {
          throw ProfileException(ProfileProblem.other, err.message);
        }
      }
      // Their key goes to their mailbox now.
      await _then(_keepFollowsGoing());
      return;
    }
    await _then(_done('POST', '/v1/requests/${Uri.encodeComponent(u)}/approve'));
  }

  @override
  Future<void> decline(String u) async {
    final f = follows;
    if (f != null) {
      final e = await _localByName(FollowDirection.follower, u);
      if (e != null) await f.setState(e, 'removed');
      notifyListeners();
      return;
    }
    await _then(_done('POST', '/v1/requests/${Uri.encodeComponent(u)}/decline'));
  }

  @override
  Future<void> removeFollower(String u) async {
    final f = follows;
    if (f != null) {
      final e = await _localByName(FollowDirection.follower, u);
      if (e == null) return;
      await f.setState(e, 'removed');
      await _dropViewer(u);
      // A new key that they do not get; their mailbox is emptied when it is handed out.
      try {
        await _backend.prefsSet(_rotateKey, '1');
      } on BackendError catch (err) {
        AppLog.add('follower keys', err);
      }
      await _then(_keepFollowsGoing());
      return;
    }
    await _then(_done('DELETE', '/v1/followers/${Uri.encodeComponent(u)}'));
  }
  @override
  Future<void> block(String u) async {
    await _done('POST', '/v1/blocks/${Uri.encodeComponent(u)}');
    final f = follows;
    final s = _account.session;
    if (f != null && s != null) {
      // Off the list both ways, off any live share, and a new follower key they never get, so
      // their feed token stops working too.
      final out = await _localByName(FollowDirection.following, u);
      final inn = await _localByName(FollowDirection.follower, u);
      final id = out?.accountId ?? inn?.accountId;
      if (id != null) {
        await f.forget(id, u);
        if (inn != null) {
          try {
            await _backend.prefsSet(_rotateKey, '1');
          } on BackendError catch (e) {
            AppLog.add('follower keys', e);
          }
        }
      }
      await _dropViewer(u);
      await _then(_keepFollowsGoing());
      return;
    }
    await _then(Future<void>.value());
  }
  @override
  Future<void> unblock(String u) =>
      _then(_done('DELETE', '/v1/blocks/${Uri.encodeComponent(u)}'));

  @override
  ProfileCode readCode(String text) {
    final u = parseProfileCode(text, server);
    if (u == null) {
      throw ProfileException(
        ProfileProblem.notAProfileCode,
        'That is not a Waypoint profile code for this server.',
      );
    }
    return u;
  }

  @override
  Future<void> forgetLocalPhotos(String owner) async {
    if (owner.isEmpty) return;
    for (final kind in PhotoKind.values) {
      try {
        await _backend.profilePhotoRemove(owner, kind.name);
      } on BackendError catch (e) {
        AppLog.add('profile photo remove', e);
      }
    }
  }

  @override
  void clear() {
    _mine = null;
    _myFingerprint = null;
    _myWords = null;
    _photos.clear();
    _keys.clear();
    _ledgerSaid.clear();
    follows?.clear();
    notifyListeners();
  }
}

Object? _jsonOrNull(String s) {
  try {
    return jsonDecode(s);
  } on FormatException {
    return null;
  }
}

int _dayOnly(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  return DateTime.utc(d.year, d.month, d.day, 12).millisecondsSinceEpoch;
}
