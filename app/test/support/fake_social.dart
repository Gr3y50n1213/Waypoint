import 'dart:async';

import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/post_media.dart';
import 'package:waypoint_app/social_service.dart';

/// A social service with a small made-up world, for screen tests. Everything it is asked is
/// written to [log].
class FakeSocial extends SocialService {
  FakeSocial({this.available = true});

  @override
  bool available;
  final log = <String>[];
  final shared = <String, (String, Audience)>{};
  List<FeedPost> posts = [];
  List<PostComment> commentList = [];

  /// Who cheered, by post id, for the Cheers sheet.
  Map<String, List<String>> cheerersOf = {};
  List<Alert> alertList = [];
  int unread = 0;
  SocialException? failNext;

  /// When set, [share] waits for it: a post stays on its way.
  Completer<void>? shareGate;

  /// When set, [feed] throws this (anything, not only a SocialException).
  Object? feedFails;

  void _maybeFail() {
    final f = failNext;
    if (f != null) {
      failNext = null;
      throw f;
    }
  }

  @override
  Audience audienceOf(String activityId) =>
      shared[activityId]?.$2 ?? Audience.onlyYou;
  @override
  String? postOf(String activityId) => shared[activityId]?.$1;
  @override
  String? activityOf(String postId) {
    for (final e in shared.entries) {
      if (e.value.$1 == postId) return e.key;
    }
    return null;
  }

  @override
  int get unreadAlerts => unread;

  @override
  Future<void> share(LogItem item, Audience audience, {String? postId}) async {
    log.add('share ${item.id} ${audience.name}');
    _maybeFail();
    await shareGate?.future;
    if (audience == Audience.onlyYou) {
      shared.remove(item.id);
    } else {
      shared[item.id] = (
        shared[item.id]?.$1 ?? postId ?? 'post-${item.id}',
        audience,
      );
    }
    notifyListeners();
  }

  @override
  Future<void> adopt(
    String activityId,
    String postId,
    Audience audience,
  ) async {
    if (shared.containsKey(activityId) || activityOf(postId) != null) return;
    log.add('adopt $activityId $postId');
    shared[activityId] = (postId, audience);
    notifyListeners();
  }

  @override
  Future<bool> moveShare(String from, String to) async {
    final v = shared[from];
    if (v == null || shared.containsKey(to)) return false;
    log.add('move $from $to');
    shared.remove(from);
    shared[to] = v;
    notifyListeners();
    return true;
  }

  @override
  Future<void> withdraw(String activityId) async {
    if (!shared.containsKey(activityId)) return;
    log.add('withdraw $activityId');
    _maybeFail();
    shared.remove(activityId);
    notifyListeners();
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
    log.add(
      'note $text ${media.length} ${audience.name}${sensitive ? ' sensitive' : ''}',
    );
    _maybeFail();
  }

  @override
  Future<void> report(
    String kind,
    String id,
    String reason, {
    String? code,
    bool? check,
  }) async {
    log.add(
      'report $kind $id $reason${code == null ? '' : ' [$code]'}${check == null ? '' : ' check=$check'}',
    );
    _maybeFail();
  }

  /// What [standing] answers, and what [appeal] answers.
  ModStanding? standingNow;
  String appealAnswer = 'waiting';

  @override
  Future<ModStanding?> standing() async => standingNow;

  /// People this member stopped messages with by reporting (message stops).
  List<String> stops = [];

  @override
  Future<List<String>> messageStops() async => [...stops];

  @override
  Future<void> liftMessageStop(String username) async {
    log.add('lift $username');
    stops.remove(username);
  }

  @override
  Future<String> appeal(String kind, String id) async {
    log.add('appeal $kind $id');
    _maybeFail();
    return appealAnswer;
  }

  @override
  Future<void> deletePostId(String id) async {
    log.add('delete $id');
    _maybeFail();
  }

  @override
  Future<void> deletePost(FeedPost post) async {
    log.add('delete ${post.id}');
    _maybeFail();
    posts = [
      for (final p in posts)
        if (p.id != post.id) p,
    ];
  }

  @override
  Future<PostBatch> postsOf(String username, {int? before}) async {
    log.add('postsOf $username${before == null ? '' : ' before $before'}');
    _maybeFail();
    return PostBatch([
      for (final p in before == null ? posts : olderPosts)
        if (p.owner == username) p,
    ], older: before == null ? olderFrom : null);
  }

  @override
  Future<PostBatch> feed({int? before}) async {
    log.add(before == null ? 'feed' : 'feed before $before');
    final f = feedFails;
    if (f != null) throw f;
    _maybeFail();
    if (before != null) return PostBatch(olderPosts);
    return PostBatch(posts, older: olderFrom);
  }

  /// Set to say the server has older posts from here, and what they are.
  int? olderFrom;
  List<FeedPost> olderPosts = [];

  @override
  Future<FeedPost> cheer(FeedPost post, bool on) async {
    log.add('cheer ${post.id} $on');
    _maybeFail();
    return post.withCheer(on);
  }

  @override
  Future<List<String>> cheerers(FeedPost post) async {
    log.add('cheerers ${post.id}');
    _maybeFail();
    return cheerersOf[post.id] ?? const [];
  }

  @override
  Future<List<PostComment>> comments(FeedPost post) async {
    log.add('comments ${post.id}');
    return commentList;
  }

  @override
  Future<PostComment> comment(
    FeedPost post,
    String text, {
    String? replyTo,
  }) async {
    log.add('comment ${post.id} ${text.trim()} ${replyTo ?? '-'}');
    _maybeFail();
    return PostComment(
      id: 'new${commentList.length}',
      author: 'maria',
      createdMs: 0,
      text: text.trim(),
      replyTo: replyTo,
      mine: true,
    );
  }

  @override
  Future<void> deleteComment(FeedPost post, PostComment c) async {
    log.add('delete ${c.id}');
  }

  @override
  Future<List<Alert>> alerts() async {
    log.add('alerts');
    return alertList;
  }

  @override
  Future<void> markAlertsRead() async {
    log.add('read');
    unread = 0;
    notifyListeners();
  }

  List<Chat> chatList = [];
  final messagesOf = <String, List<ChatMessage>>{};
  int unreadChats = 0;

  @override
  int get unreadMessages => unreadChats;

  @override
  Future<List<Chat>> chats() async {
    log.add('chats');
    _maybeFail();
    final n = chatList.fold<int>(0, (n, c) => n + (c.muted ? 0 : c.unread));
    if (n != unreadChats) {
      unreadChats = n;
      notifyListeners();
    }
    return chatList;
  }

  @override
  Future<void> deleteChat(Chat chat) async {
    log.add('delete ${chat.id}');
    _maybeFail();
    chatList = [
      for (final c in chatList)
        if (c.id != chat.id) c,
    ];
  }

  @override
  Future<Chat> startChat(List<String> usernames) async {
    log.add('start ${usernames.join(',')}');
    _maybeFail();
    final c = Chat(
      id: 'c${chatList.length + 1}',
      members: ['maria', ...usernames],
      lastSeq: 0,
      lastMs: 0,
      unread: 0,
    );
    chatList = [c, ...chatList];
    return c;
  }

  @override
  Future<List<ChatMessage>> messages(Chat chat, {int after = 0}) async {
    log.add('messages ${chat.id} $after');
    return [
      for (final m in messagesOf[chat.id] ?? const <ChatMessage>[])
        if (m.seq > after) m,
    ];
  }

  @override
  Future<ChatMessage> send(Chat chat, String text) async {
    log.add('send ${chat.id} ${text.trim()}');
    _maybeFail();
    final list = messagesOf[chat.id] ??= [];
    final m = ChatMessage(
      seq: list.length + 1,
      id: 'm${list.length + 1}',
      sender: 'maria',
      createdMs: DateTime(2026, 11, 4, 9).millisecondsSinceEpoch,
      text: text.trim(),
      mine: true,
    );
    list.add(m);
    return m;
  }

  @override
  Future<void> markChatRead(Chat chat, int seq) async {
    log.add('chatRead ${chat.id} $seq');
    unreadChats = 0;
    notifyListeners();
  }
}

FeedPost friendPost({
  String id = 'p1',
  bool cheered = false,
  int cheers = 2,
  PostLock lock = PostLock.open,
}) => FeedPost(
  id: id,
  owner: 'jo',
  ownerAccountId: 'acc2',
  audience: Audience.followers,
  epoch: 1,
  createdMs: 1767254500000,
  cheers: cheers,
  cheered: cheered,
  comments: 1,
  mine: false,
  lock: lock,
  activity: lock == PostLock.open
      ? const SharedActivity(
          name: 'Bridge loop',
          sport: 'ride',
          startMs: 1767254400000,
          distanceM: 42100,
          movingS: 5460,
          elapsedS: 5600,
          ascentM: 120,
          avgHr: 141,
          maxHr: 166,
          efforts: 1,
          track: [(48.6, 2.02), (48.61, 2.03)],
        )
      : null,
);
