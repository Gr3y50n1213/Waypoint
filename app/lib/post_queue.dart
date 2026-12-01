import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'backend.dart';
import 'diagnostics.dart';
import 'post_media.dart';
import 'social_service.dart';

/// A post of words with photos or a video, waiting to be sent.
class PendingPost {
  PendingPost({
    required this.id,
    required this.text,
    required this.media,
    required this.audience,
    required this.createdMs,
    this.error,
    this.activityId,
    this.accountId,
    this.offline = false,
    this.sensitive = false,
  });

  /// The account that wrote it: it is sent only as that account, and only it sees it waiting
  /// (independent review 2026-11-25, A1: on a phone two people share).
  String? accountId;

  /// The poster chose to post it marked sensitive (the photo check warned them).
  final bool sensitive;

  /// Set when the post shares one of your activities (with these words and photos).
  final String? activityId;

  final String id;
  final String text;
  List<LocalMedia> media;
  final Audience audience;
  final int createdMs;

  /// Why the last try failed, in plain words; null while waiting or sending.
  String? error;

  /// The last try failed only because there was no connection; it goes by itself once back online.
  bool offline;

  /// Bytes sent and to send, while sending.
  (int, int)? progress;
  bool sending = false;

  /// Cancelled while sending: it stops before the next item and is never posted.
  bool cancelled = false;

  Map<String, Object?> toJson() => {
    'id': id,
    'text': text,
    'media': [for (final m in media) m.toJson()],
    'audience': audience.name,
    'created': createdMs,
    if (activityId != null) 'activity': activityId,
    if (accountId != null) 'account': accountId,
    if (error != null) 'error': error,
    if (offline) 'offline': true,
    if (sensitive) 'sensitive': true,
  };

  static PendingPost? fromJson(Object? j) {
    if (j is! Map || j['id'] is! String) return null;
    return PendingPost(
      id: j['id'] as String,
      text: j['text'] as String? ?? '',
      media: [
        for (final m in (j['media'] as List? ?? const []))
          ?LocalMedia.fromJson(m),
      ],
      audience: Audience.values.firstWhere(
        (a) => a.name == j['audience'],
        orElse: () => Audience.followers,
      ),
      createdMs: (j['created'] as num?)?.toInt() ?? 0,
      error: j['error'] as String?,
      offline: j['offline'] == true,
      activityId: j['activity'] as String?,
      accountId: j['account'] as String?,
      sensitive: j['sensitive'] == true,
    );
  }
}

/// Posts you made, sent in the background one at a time, kept on the phone until they arrive.
/// A post that cannot be sent waits and tries again by itself (every [retryEvery], and when
/// you open the Feed); followers see it only once every photo and video has arrived.
class PostQueue extends ChangeNotifier {
  PostQueue(
    this._backend,
    this._social, {
    this.retryEvery = const Duration(minutes: 1),
    String? Function()? account,
  }) : _account = account ?? (() => null);

  final Backend _backend;
  final SocialService _social;
  final Duration retryEvery;

  /// Who is signed in now (their account id), or null.
  final String? Function() _account;

  /// Every waiting post on this phone, whoever wrote it.
  final List<PendingPost> posts = [];

  /// The waiting posts of the account signed in now: the only ones sent or shown.
  List<PendingPost> get mine {
    final me = _account();
    return [
      for (final p in posts)
        if (p.accountId == me) p,
    ];
  }

  /// Where an activity's words and photos are kept; set by AppDeps.
  ExtrasStore? extras;
  bool _loaded = false;
  bool _running = false;
  Timer? _retry;
  static const _key = 'posts.pending';

  /// Posts to take down that could not be when their activities were joined: (account, activity),
  /// tried again at every run until they go (review LOW 2026-11-25). Sealed, like the queue.
  static const _takeDownKey = 'posts.takedown';
  final _takeDown = <(String, String)>[];

  /// Called after a post arrives, so the Feed can show it.
  VoidCallback? onSent;

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await _backend.prefsGet();
      final owed = prefs[_takeDownKey];
      if (owed != null && owed.isNotEmpty) {
        for (final e in jsonDecode(owed) as List) {
          if (e is List && e.length == 2 && e[0] is String && e[1] is String) {
            _takeDown.add((e[0] as String, e[1] as String));
          }
        }
      }
      final raw = prefs[_key];
      if (raw != null && raw.isNotEmpty) {
        posts.addAll([
          for (final j in (jsonDecode(raw) as List)) ?PendingPost.fromJson(j),
        ]);
        // Kept before posts noted their account: they belong to whoever is signed in now, most
        // likely the person who wrote them.
        final me = _account();
        final unmarked = [
          for (final p in posts)
            if (p.accountId == null) p,
        ];
        if (me != null && unmarked.isNotEmpty) {
          for (final p in unmarked) {
            p.accountId = me;
          }
          await _save();
        }
      }
    } on BackendError catch (e) {
      AppLog.add('pending posts', e);
    } on FormatException catch (e) {
      AppLog.add('pending posts', e);
    }
    notifyListeners();
    if (posts.isNotEmpty || _takeDown.isNotEmpty) unawaited(run());
  }

  Future<void> _saveTakeDown() async {
    try {
      await _backend.prefsSet(
        _takeDownKey,
        _takeDown.isEmpty
            ? ''
            : jsonEncode([
                for (final (a, b) in _takeDown) [a, b],
              ]),
      );
    } on BackendError catch (e) {
      AppLog.add('save posts to take down', e);
    }
  }

  /// Takes down what is owed for the account signed in; what still fails stays for next time.
  Future<void> _takeDownOwed() async {
    final me = _account() ?? '';
    for (final t in [..._takeDown]) {
      if (t.$1 != me) continue;
      if (_social.postOf(t.$2) == null) {
        _takeDown.remove(t);
        continue;
      }
      try {
        await _social.withdraw(t.$2);
        _takeDown.remove(t);
      } on SocialException catch (e) {
        AppLog.add('take down a joined post', e);
      }
    }
    await _saveTakeDown();
  }

  Future<void> _save() async {
    try {
      await _backend.prefsSet(
        _key,
        posts.isEmpty ? '' : jsonEncode([for (final p in posts) p.toJson()]),
      );
    } on BackendError catch (e) {
      AppLog.add('save pending posts', e);
    }
  }

  /// Every prepared file a waiting post still needs.
  Set<String> get paths => {
    for (final p in posts)
      for (final m in p.media) ...[m.path, ?m.posterPath],
  };

  Future<void> add(
    String text,
    List<LocalMedia> media,
    Audience audience, {
    DateTime? now,
    String? activityId,
    bool sensitive = false,
    String? postId,
  }) async {
    // What was waiting from before is read first, so it is never read in a second time.
    await load();
    // One post per activity: a newer change replaces one still waiting, and keeps its id, so
    // the activity is never posted twice (a try whose reply was lost may have arrived).
    final same = [
      if (activityId != null)
        for (final p in mine)
          if (p.activityId == activityId) p,
    ];
    posts.removeWhere((p) => same.contains(p) && !p.sending);
    posts.insert(
      0,
      PendingPost(
        // [postId]: the id a try already used (its reply may have been lost), so a retry
        // updates that post instead of making a second.
        id: same.isEmpty ? (postId ?? newItemId()) : same.first.id,
        activityId: activityId,
        accountId: _account(),
        text: text,
        media: media,
        audience: audience,
        createdMs: (now ?? DateTime.now()).millisecondsSinceEpoch,
        sensitive: sensitive,
      ),
    );
    notifyListeners();
    await _save();
    unawaited(run());
  }

  /// Your activity [activityId] changed on this phone (its name, notes, photos, a cut): when it
  /// is shared, its post is sent again with the change. It is the same post, updated, never a
  /// second one.
  Future<void> update(String activityId) async {
    final a = _social.audienceOf(activityId);
    if (a == Audience.onlyYou || _social.postOf(activityId) == null) return;
    final store = extras;
    await store?.load();
    final x = store?.of(activityId) ?? const ActivityExtras();
    await add(
      x.text,
      [...x.media],
      a,
      activityId: activityId,
      sensitive: x.sensitive,
    );
  }

  /// Your activities [from] were replaced by [to] (split into parts, the first being [to], or
  /// joined into [to]). The post of the first that was shared now shows [to], updated; any
  /// other post of them is taken down, so followers do not see the same time twice. The
  /// photos and words go with the post.
  Future<void> replaced(List<String> from, String to) async {
    await load();
    final me = _account();
    posts.removeWhere(
      (p) => p.accountId == me && from.contains(p.activityId) && !p.sending,
    );
    await _save();
    notifyListeners();
    var moved = false;
    for (final f in from) {
      if (!moved && await _social.moveShare(f, to)) {
        moved = true;
        final store = extras;
        if (store != null) {
          await store.load();
          if (store.of(to).isEmpty && !store.of(f).isEmpty) {
            await store.put(to, store.of(f));
          }
        }
      } else if (_social.postOf(f) != null) {
        try {
          await _social.withdraw(f);
        } on SocialException catch (e) {
          AppLog.add('take down a joined post', e);
          _takeDown.add((_account() ?? '', f));
          await _saveTakeDown();
        }
      }
    }
    if (moved) await update(to);
  }

  /// Stops sending [p] and forgets it. Items already on the server are cleared there after a day
  /// (no post points at them).
  Future<void> cancel(PendingPost p) async {
    p.cancelled = true;
    posts.remove(p);
    notifyListeners();
    await _save();
  }

  /// Tries a post that failed again now.
  Future<void> retry(PendingPost p) async {
    p.error = null;
    p.offline = false;
    notifyListeners();
    await run();
  }

  /// Sends waiting posts, oldest first, one at a time. While a run is going, returns it.
  Future<void> run() => _active ??= _run().whenComplete(() => _active = null);
  Future<void>? _active;

  Future<void> _run() async {
    if (_running || !_social.available) return;
    _running = true;
    _retry?.cancel();
    // Posts added while this run sends (a change to an activity that is going up) are taken in
    // the same run, not left for the next trigger (review LOW 2026-11-25). Each post is tried
    // once a run.
    final tried = <PendingPost>{};
    try {
      if (_takeDown.isNotEmpty) await _takeDownOwed();
      while (true) {
        final next = [
          for (final p in mine.reversed)
            if (!tried.contains(p)) p,
        ];
        if (next.isEmpty) break;
        for (final p in next) {
          tried.add(p);
          if (!posts.contains(p) || p.cancelled) continue;
          p.sending = true;
          p.error = null;
          notifyListeners();
          try {
            final activity = p.activityId;
            if (activity != null) {
              await _shareActivity(p, activity);
              posts.remove(p);
              await _save();
              onSent?.call();
              continue;
            }
            await _social.publishNote(
              p.id,
              p.text,
              p.media,
              p.audience,
              progress: (a, b) {
                p.progress = (a, b);
                notifyListeners();
              },
              onSent: (m) {
                if (p.cancelled) throw const _Cancelled();
                p.media = m;
                unawaited(_save());
              },
              sensitive: p.sensitive,
            );
            posts.remove(p);
            await _save();
            onSent?.call();
          } on _Cancelled {
            // Cancelled: nothing more to do; what reached the server is cleared there in a day.
          } on SocialException catch (e) {
            p.error = e.message;
            p.offline = e.offline;
            await _save();
          } on BackendError catch (e) {
            p.error = e.message;
            await _save();
          } finally {
            p.sending = false;
            p.progress = null;
            notifyListeners();
          }
        }
      }
    } finally {
      _running = false;
      if (mine.any((p) => p.error != null) ||
          _takeDown.any((t) => t.$1 == (_account() ?? ''))) {
        _retry = Timer(retryEvery, () => unawaited(run()));
      }
    }
  }

  /// Your activity with these words and photos: they join the activity, then it is shared.
  Future<void> _shareActivity(PendingPost p, String activityId) async {
    final store = extras;
    final items = await _backend.list();
    final item = items.where((i) => i.id == activityId).firstOrNull;
    if (item == null) {
      throw const SocialException('That activity is no longer in your log.');
    }
    if (store != null) {
      await store.load();
      final x = store.of(activityId);
      // What already arrived for this post (a try before this one) is not sent again.
      final arrived = {
        for (final m in x.media)
          if (m.sent != null) m.path: m,
      };
      await store.put(
        activityId,
        x.copyWith(
          media: [
            for (final m in p.media)
              m.sent == null ? (arrived[m.path] ?? m) : m,
          ],
          text: p.text.isEmpty ? x.text : p.text,
          // The check ran on these photos: the mark goes with them to later shares.
          sensitive: p.sensitive,
        ),
      );
    }
    void progress() {
      p.progress = _social.sharing.value;
      notifyListeners();
    }

    _social.sharing.addListener(progress);
    if (p.sensitive) _social.sensitiveShares.add(activityId);
    try {
      await _social.share(item, p.audience, postId: p.id);
    } finally {
      _social.sharing.removeListener(progress);
    }
  }

  @override
  void dispose() {
    _retry?.cancel();
    super.dispose();
  }
}

class _Cancelled implements Exception {
  const _Cancelled();
}
