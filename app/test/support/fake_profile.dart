import 'dart:typed_data';

import 'package:waypoint_app/backend.dart' show PhotoCrop;
import 'package:waypoint_app/medals.dart';
import 'package:waypoint_app/private_follows.dart';
import 'package:waypoint_app/profile_service.dart';

/// A profile service with a small made-up world, for screen tests. Everything it is asked is
/// written to [log]; people it does not know are "not found".
class FakeProfile extends ProfileService {
  FakeProfile({this.available = true, MyProfile? mine})
    : _mine = mine ?? defaultMine();

  @override
  final bool available;

  /// Follows the server cannot see, when a test sets them.
  @override
  PrivateFollows? follows;

  /// How many times the identity keys were asked to be opened.
  int identityOpened = 0;
  @override
  Future<void> ensureIdentity() async => identityOpened++;
  @override
  String get server => 'srv.test';

  MyProfile? _mine;
  final log = <String>[];
  Map<String, PersonView> people = {};
  List<PersonEntry> found = [];
  List<PersonEntry> followersList = [];
  List<PersonEntry> followingList = [];
  List<PersonEntry> requestList = [];
  List<PersonEntry> blockedList = [];
  Map<String, Uint8List> kept = {};
  Uint8List? picked;
  ProfileException? failNext;
  Future<void> Function()? hold;

  static MyProfile defaultMine({
    bool isPublic = false,
    bool findable = false,
    int requests = 0,
  }) => MyProfile(
    username: 'maria',
    displayName: 'Maria Reyes',
    bio: 'Early runs and long walks.',
    isPublic: isPublic,
    findable: findable,
    followers: 12,
    following: 31,
    requests: requests,
    hasAvatar: false,
    hasCover: false,
    photoRev: 0,
  );

  Future<void> _step(String what) async {
    log.add(what);
    await hold?.call();
    final f = failNext;
    if (f != null) {
      failNext = null;
      throw f;
    }
  }

  @override
  MyProfile? get mine => _mine;

  String? safetyWords;
  @override
  String? get mySafetyWords => safetyWords;

  @override
  Future<FollowerKeys> syncFollowerKeys() async {
    log.add('syncFollowerKeys');
    return const FollowerKeys();
  }

  @override
  Future<void> trustKeys(String username, String fingerprint) =>
      _step('trust:$username:$fingerprint');
  @override
  String? get myCode => 'waypoint-profile:1:maria@srv.test';

  @override
  Future<MyProfile?> refresh() async {
    await _step('refresh');
    notifyListeners();
    return _mine;
  }

  @override
  Future<MyProfile> save({
    required String displayName,
    required String bio,
    required bool isPublic,
    required bool findable,
  }) async {
    await _step('save:$displayName|$bio|$isPublic|$findable');
    final m = _mine!;
    _mine = MyProfile(
      username: m.username,
      displayName: displayName,
      bio: bio,
      isPublic: isPublic,
      findable: findable,
      followers: m.followers,
      following: m.following,
      requests: m.requests,
      hasAvatar: m.hasAvatar,
      hasCover: m.hasCover,
      photoRev: m.photoRev,
    );
    notifyListeners();
    return _mine!;
  }

  /// The part kept on the crop screen the last time a photo was chosen.
  PhotoCrop? lastCrop;

  @override
  Future<Uint8List?> myPhoto(PhotoKind kind) async => kept[kind.name];

  @override
  Future<bool> choosePhoto(PhotoKind kind, {PhotoCropper? crop}) async {
    await _step('choose:${kind.name}');
    final p = picked;
    if (p == null) return false;
    if (crop != null) {
      final c = await crop(p);
      if (c == null) return false;
      lastCrop = c;
    }
    kept[kind.name] = p;
    notifyListeners();
    return true;
  }

  /// What the last showMedals asked for (null: never asked).
  List<Medal>? shownMedals;

  @override
  Future<void> showMedals(List<Medal> shown) async => shownMedals = shown;

  @override
  Future<void> removePhoto(PhotoKind kind) async {
    await _step('removePhoto:${kind.name}');
    kept.remove(kind.name);
    notifyListeners();
  }

  @override
  Future<Uint8List?> photoOf(PersonView person, PhotoKind kind) async => null;

  /// Photos of people in lists, by username.
  Map<String, Uint8List> listPhotos = {};

  @override
  Future<Uint8List?> avatarOf(PersonEntry person) async =>
      person.hasAvatar ? listPhotos[person.username] : null;

  @override
  Future<PersonView> person(
    String username, {
    String? expectedFingerprint,
  }) async {
    await _step('person:$username');
    if (expectedFingerprint != null) log.add('expect:$expectedFingerprint');
    final p = people[username];
    if (p == null) {
      throw ProfileException(
        ProfileProblem.notFound,
        'That profile is not available.',
      );
    }
    return p;
  }

  @override
  Future<List<PersonEntry>> search(String query) async {
    await _step('search:$query');
    return found;
  }

  @override
  Future<Relation> follow(String username) async {
    await _step('follow:$username');
    final p = people[username]!;
    final r = p.isPublic ? Relation.following : Relation.requested;
    people[username] = PersonView(
      username: p.username,
      displayName: p.displayName,
      isPublic: p.isPublic,
      relation: r,
      followsYou: p.followsYou,
      bio: p.bio,
      followers: p.followers,
      following: p.following,
    );
    return r;
  }

  @override
  Future<void> unfollow(String username) async {
    await _step('unfollow:$username');
    final p = people[username]!;
    people[username] = PersonView(
      username: p.username,
      displayName: p.displayName,
      isPublic: p.isPublic,
      relation: Relation.none,
      followsYou: p.followsYou,
      bio: p.bio,
      followers: p.followers,
      following: p.following,
    );
  }

  @override
  Future<List<PersonEntry>> followers() async {
    await _step('followers');
    return followersList;
  }

  @override
  Future<List<PersonEntry>> following() async {
    await _step('following');
    return followingList;
  }

  @override
  Future<List<PersonEntry>> requests() async {
    await _step('requests');
    return requestList;
  }

  @override
  Future<List<PersonEntry>> blocked() async {
    await _step('blocked');
    return blockedList;
  }

  @override
  Future<void> approve(String username) async {
    await _step('approve:$username');
    requestList = [
      for (final p in requestList)
        if (p.username != username) p,
    ];
  }

  @override
  Future<void> decline(String username) async {
    await _step('decline:$username');
    requestList = [
      for (final p in requestList)
        if (p.username != username) p,
    ];
  }

  @override
  Future<void> removeFollower(String username) async {
    await _step('removeFollower:$username');
    followersList = [
      for (final p in followersList)
        if (p.username != username) p,
    ];
  }

  @override
  Future<void> block(String username) => _step('block:$username');

  @override
  Future<void> unblock(String username) async {
    await _step('unblock:$username');
    blockedList = [
      for (final p in blockedList)
        if (p.username != username) p,
    ];
  }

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
    log.add('forget:$owner');
    kept.clear();
  }

  @override
  void clear() {
    log.add('clear');
    _mine = null;
    notifyListeners();
  }

  /// Keys per username for the social tests; trusted unless a test says otherwise.
  final keys = <String, PersonKeys>{};

  @override
  Future<PersonKeys?> keysOf(String username) async => keys[username];
}
