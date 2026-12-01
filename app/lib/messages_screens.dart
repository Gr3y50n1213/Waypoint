import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'deps.dart';
import 'device_locked.dart';
import 'diagnostics.dart';
import 'safety_sheets.dart';
import 'design/wp_overlays.dart';
import 'design/components.dart';
import 'design/wp_controls.dart';
import 'design/wp_haptics.dart';
import 'design/wp_icons.dart';
import 'design/wp_layout.dart';
import 'design/wp_profile.dart';
import 'design/wp_swipe.dart';
import 'profile_service.dart';
import 'social_service.dart';
import 'theme.dart';
import 'adaptive.dart';
import 'format.dart' show calendarDays;

// Messages (wireframes docs/design/wireframes/feed-screens.html, section 5): locked end to end,
// with people you follow or who follow you.

void _say(BuildContext context, String message) => ScaffoldMessenger.of(context)
  ..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(content: Text(message)));

String _me(AppDeps d) => d.account.session?.username ?? '';

/// The paper plane in the Feed's top bar, with the number of unread messages.
class MessagesButton extends StatelessWidget {
  const MessagesButton({super.key, required this.deps});
  final AppDeps deps;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: deps.social,
    builder: (context, _) {
      final n = deps.social.unreadMessages;
      final c = context.wp;
      return Stack(
        clipBehavior: Clip.none,
        children: [
          WpIconButton(
            icon: const Icon(WpIcons.send),
            tooltip: n > 0 ? 'Messages, $n unread' : 'Messages',
            size: 28,
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => MessagesPage(deps: deps)),
            ),
          ),
          if (n > 0)
            Positioned(
              right: -4,
              top: -4,
              child: IgnorePointer(
                child: Container(
                  constraints: const BoxConstraints(minWidth: 24),
                  height: 24,
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: c.primary,
                    borderRadius: BorderRadius.circular(99),
                  ),
                  child: Text(
                    n > 99 ? '99+' : '$n',
                    style: TextStyle(
                      color: c.onPrimary,
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ),
            ),
        ],
      );
    },
  );
}

/// One face, or two overlapping for a group.
class ChatFace extends StatelessWidget {
  const ChatFace({super.key, required this.others, this.size = 48});
  final List<String> others;
  final double size;

  @override
  Widget build(BuildContext context) {
    if (others.length < 2) {
      return WpAvatar(name: others.isEmpty ? '?' : others.first, size: size);
    }
    final small = size * 0.66;
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        children: [
          Positioned(
            left: 0,
            top: 0,
            child: WpAvatar(name: others[0], size: small),
          ),
          Positioned(
            right: 0,
            bottom: 0,
            child: WpAvatar(name: others[1], size: small, ring: true),
          ),
        ],
      ),
    );
  }
}

/// "9:41" today, "Mon" this week, "4 Nov" before.
String chatTime(int ms, {DateTime? now}) {
  if (ms <= 0) return '';
  final t = DateTime.fromMillisecondsSinceEpoch(ms);
  final n = now ?? DateTime.now();
  final ago = calendarDays(t, n);
  if (ago == 0) {
    return '${t.hour}:${t.minute.toString().padLeft(2, '0')}';
  }
  const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  if (ago < 7) return days[t.weekday - 1];
  const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  return '${t.day} ${months[t.month - 1]}';
}

class MessagesPage extends StatefulWidget {
  const MessagesPage({super.key, required this.deps});
  final AppDeps deps;

  @override
  State<MessagesPage> createState() => _MessagesPageState();
}

class _MessagesPageState extends State<MessagesPage> {
  List<Chat>? _chats;
  String? _error;

  /// Chats swiped away whose Undo has not run out yet; they go from the server after.
  final Set<String> _deleting = {};

  /// What is typed in the search box; chats whose people do not match are hidden.
  String _filter = '';

  /// The newest message of each conversation, opened on this phone, by conversation and place.
  final Map<String, String> _previews = {};
  bool _loadingPreviews = false;

  /// Opens the newest message of each conversation, a few at a time and only for ones not seen
  /// yet; the rows say how many messages there are until the text arrives.
  Future<void> _loadPreviews(List<Chat> chats) async {
    if (_loadingPreviews) return;
    _loadingPreviews = true;
    try {
      for (final chat in chats.take(30)) {
        final key = '${chat.id}:${chat.lastSeq}';
        if (_previews.containsKey(key) || chat.lastSeq == 0) continue;
        try {
          final msg = await _d.social.lastMessage(chat);
          if (!mounted) return;
          if (msg != null) {
            final text = msg.text ?? 'Message could not be opened';
            setState(() => _previews[key] = msg.mine ? 'You: $text' : text);
          }
        } on SocialException {
          // A preview that will not open leaves the count; the chat itself still works.
        }
      }
    } finally {
      _loadingPreviews = false;
    }
  }

  AppDeps get _d => widget.deps;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final list = await _d.social.chats();
      if (mounted) {
        setState(() {
          _chats = list;
          _error = null;
        });
        unawaited(_loadPreviews(list));
      }
    } on SocialException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _open(Chat c) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ChatPage(deps: _d, chat: c),
      ),
    );
    await _load();
  }

  /// Takes the chat out of the list at once and deletes it when Undo has run out.
  void _delete(Chat chat) {
    setState(() => _deleting.add(chat.id));
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger
        .showSnackBar(
          SnackBar(
            content: const Text('Chat deleted'),
            // Gone after a few seconds; with an action Flutter would otherwise keep it up.
            persist: false,
            duration: const Duration(seconds: 5),
            action: SnackBarAction(label: 'Undo', onPressed: () {}),
          ),
        )
        .closed
        .then((why) async {
          if (why == SnackBarClosedReason.action) {
            if (mounted) setState(() => _deleting.remove(chat.id));
            return;
          }
          try {
            await _d.social.deleteChat(chat);
          } on SocialException catch (e) {
            if (mounted) {
              setState(() => _deleting.remove(chat.id));
              _say(context, e.message);
            }
            return;
          }
          if (mounted) {
            _deleting.remove(chat.id);
            await _load();
          }
        });
  }

  Future<void> _actions(Chat chat) async {
    final me = _me(_d);
    final a = await showWpActions<int>(
      context,
      title: chat.title(me),
      actions: [
        const WpAction(0, 'Delete chat', WpIcons.delete, destructive: true),
      ],
    );
    if (!mounted || a != 0) return;
    final others = chat.others(me);
    final ok = await showWpConfirm(
      context,
      title: 'Delete this chat?',
      message: others.length == 1
          ? 'Its messages are removed from all your devices. @${others.first} keeps their copy and can still message you.'
          : 'Its messages are removed from all your devices. You stay in the group, and new messages appear here.',
      confirm: 'Delete',
      destructive: true,
    );
    if (ok && mounted) _delete(chat);
  }

  Future<void> _new() async {
    final chat = await Navigator.of(context).push<Chat>(
      MaterialPageRoute<Chat>(builder: (_) => NewChatPage(deps: _d)),
    );
    if (chat != null && mounted) await _open(chat);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = context.wp;
    final list = _chats;
    final me = _me(_d);
    return Scaffold(
      body: SafeArea(
        child: ContentColumn(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(Sp.s, Sp.s, Sp.s, Sp.s),
                child: Row(
                  children: [
                    WpIconButton(
                      tooltip: 'Back',
                      size: 28,
                      constraints: const BoxConstraints(
                        minWidth: 52,
                        minHeight: 52,
                      ),
                      icon: Icon(WpIcons.back, color: c.ink),
                      onPressed: () => Navigator.of(context).maybePop(),
                    ),
                    const SizedBox(width: Sp.xs),
                    Expanded(
                      child: Semantics(
                        header: true,
                        child: Text(
                          'Messages',
                          style: TextStyle(
                            fontSize: 34,
                            height: 1.15,
                            fontWeight: FontWeight.w800,
                            color: c.ink,
                          ),
                        ),
                      ),
                    ),
                    WpIconButton(
                      tooltip: 'New message',
                      size: 28,
                      constraints: const BoxConstraints(
                        minWidth: 52,
                        minHeight: 52,
                      ),
                      icon: Icon(WpIcons.edit, color: c.ink),
                      onPressed: _new,
                    ),
                  ],
                ),
              ),
              if (list != null && list.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.s),
                  child: Container(
                    height: 56,
                    padding: const EdgeInsets.symmetric(horizontal: 18),
                    decoration: BoxDecoration(
                      color: c.surfaceAlt,
                      borderRadius: BorderRadius.circular(Rad.card),
                    ),
                    child: Row(
                      children: [
                        Icon(WpIcons.search, color: c.inkMuted),
                        const SizedBox(width: 14),
                        Expanded(
                          child: WpTextField(
                            onChanged: (v) =>
                                setState(() => _filter = v.trim()),
                            textInputAction: TextInputAction.search,
                            decoration: InputDecoration(
                              hintText: 'Search people',
                              border: InputBorder.none,
                              enabledBorder: InputBorder.none,
                              focusedBorder: InputBorder.none,
                              filled: false,
                              isCollapsed: true,
                              hintStyle: TextStyle(
                                fontSize: 18,
                                color: c.inkMuted,
                              ),
                            ),
                            style: TextStyle(fontSize: 18, color: c.ink),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              Expanded(
                child: _error != null
                    ? ListView(
                        padding: const EdgeInsets.all(Sp.l),
                        children: [
                          NoticeBanner(
                            _error!,
                            icon: WpIcons.error,
                            tone: PillTone.danger,
                          ),
                        ],
                      )
                    : list == null
                    ? const Center(child: WpSpinner(size: 28))
                    : RefreshIndicator(
                        onRefresh: _load,
                        child: ListView(
                          padding: const EdgeInsets.fromLTRB(
                            Sp.s,
                            0,
                            Sp.s,
                            Sp.l,
                          ),
                          children: [
                            DeviceLockedBanner(deps: _d, onOpened: _load),
                            if (!list.any(
                              (ch) => !ch.hidden && !_deleting.contains(ch.id),
                            ))
                              Padding(
                                padding: const EdgeInsets.all(Sp.s),
                                child: EmptyState(
                                  'No messages yet. Start one with someone you follow or who follows you.',
                                  icon: WpIcons.send,
                                  actionLabel: 'New message',
                                  onAction: _new,
                                ),
                              ),
                            for (final chat in list.where(
                              (ch) =>
                                  !ch.hidden &&
                                  !_deleting.contains(ch.id) &&
                                  (_filter.isEmpty ||
                                      ch
                                          .title(me)
                                          .toLowerCase()
                                          .contains(_filter.toLowerCase())),
                            ))
                              WpSwipeToDelete(
                                id: chat.id,
                                semanticLabel:
                                    'Delete chat with ${chat.title(me)}',
                                onSwiped: () => _delete(chat),
                                child: _ChatRow(
                                  chat: chat,
                                  me: me,
                                  preview:
                                      _previews['${chat.id}:${chat.lastSeq}'],
                                  onTap: () => _open(chat),
                                  onLongPress: () => _actions(chat),
                                ),
                              ),
                            const SizedBox(height: Sp.l),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(
                                  WpIcons.filled(WpIcons.lock),
                                  size: 13,
                                  color: c.positive,
                                ),
                                const SizedBox(width: Sp.xs),
                                Flexible(
                                  child: Text(
                                    'Only the people in a chat can read it. Not even the server.',
                                    textAlign: TextAlign.center,
                                    style: t.textTheme.bodySmall,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ChatRow extends StatelessWidget {
  const _ChatRow({
    required this.chat,
    required this.me,
    required this.onTap,
    this.onLongPress,
    this.preview,
  });
  final Chat chat;
  final String me;

  /// The newest message, once it has been opened.
  final String? preview;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = context.wp;
    final unread = chat.unread > 0 && !chat.muted;
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: BorderRadius.circular(Rad.card),
        onTap: onTap,
        onLongPress: onLongPress == null
            ? null
            : () {
                WpHaptics.play(WpHaptic.longPress);
                onLongPress!();
              },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Sp.s, vertical: Sp.s),
          child: Row(
            children: [
              ChatFace(others: chat.others(me)),
              const SizedBox(width: Sp.m),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      chat.title(me),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 19,
                        color: c.ink,
                        fontWeight: unread ? FontWeight.w800 : FontWeight.w700,
                      ),
                    ),
                    Text(
                      chat.lastSeq == 0
                          ? 'No messages yet'
                          : preview ??
                                (unread
                                    ? '${chat.unread} new ${chat.unread == 1 ? 'message' : 'messages'}'
                                    : '${chat.lastSeq} ${chat.lastSeq == 1 ? 'message' : 'messages'}'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.textTheme.bodySmall?.copyWith(
                        color: unread ? c.ink : null,
                        fontWeight: unread ? FontWeight.w700 : null,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: Sp.s),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    chatTime(chat.lastMs),
                    style: t.textTheme.bodySmall?.copyWith(
                      color: unread ? c.primary : null,
                      fontWeight: unread ? FontWeight.w800 : null,
                    ),
                  ),
                  const SizedBox(height: 4),
                  if (unread)
                    Container(
                      constraints: const BoxConstraints(minWidth: 28),
                      height: 28,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: c.primary,
                        borderRadius: BorderRadius.circular(99),
                      ),
                      child: Text(
                        '${chat.unread}',
                        style: TextStyle(
                          color: c.onPrimary,
                          fontSize: 14,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    )
                  else if (chat.muted)
                    Icon(WpIcons.alertsOff, size: 24, color: c.inkMuted)
                  else
                    const SizedBox(height: 28),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Choose who to message: people you follow and people who follow you.
class NewChatPage extends StatefulWidget {
  const NewChatPage({super.key, required this.deps});
  final AppDeps deps;

  @override
  State<NewChatPage> createState() => _NewChatPageState();
}

class _NewChatPageState extends State<NewChatPage> {
  List<PersonEntry>? _people;
  final _chosen = <String>{};
  String? _error;
  bool _busy = false;

  AppDeps get _d => widget.deps;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final following = await _d.profile.following();
      final followers = await _d.profile.followers();
      final seen = <String>{};
      final all =
          [
            for (final p in [...following, ...followers])
              if (seen.add(p.username)) p,
          ]..sort(
            (a, b) => a.displayName.toLowerCase().compareTo(
              b.displayName.toLowerCase(),
            ),
          );
      if (mounted) setState(() => _people = all);
    } on ProfileException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _start() async {
    if (_chosen.isEmpty || _busy) return;
    setState(() => _busy = true);
    try {
      final chat = await _d.social.startChat(_chosen.toList());
      WpHaptics.play(WpHaptic.confirm);
      if (mounted) Navigator.of(context).pop(chat);
    } on SocialException catch (e) {
      WpHaptics.play(WpHaptic.reject);
      if (mounted) _say(context, e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final people = _people;
    final c = context.wp;
    return WpPage(
      title: 'New message',
      body: _error != null
          ? Padding(
              padding: const EdgeInsets.all(Sp.l),
              child: NoticeBanner(
                _error!,
                icon: WpIcons.error,
                tone: PillTone.danger,
              ),
            )
          : people == null
          ? const Center(child: WpSpinner(size: 28))
          : people.isEmpty
          ? ListView(
              padding: const EdgeInsets.all(Sp.l),
              children: const [
                EmptyState(
                  'You can message people you follow or who follow you. Find people on the Feed tab.',
                  icon: WpIcons.findPeople,
                ),
              ],
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.l),
              children: [
                WpGroup([
                  for (final p in people)
                    Semantics(
                      selected: _chosen.contains(p.username),
                      child: WpGroupRow(
                        p.displayName.isEmpty ? p.username : p.displayName,
                        subtitle: '@${p.username}',
                        leading: WpAvatar(
                          name: p.displayName.isEmpty
                              ? p.username
                              : p.displayName,
                          size: 36,
                        ),
                        trailing: _chosen.contains(p.username)
                            ? Icon(
                                WpIcons.filled(WpIcons.done),
                                color: c.primary,
                              )
                            : Icon(WpIcons.dot, color: c.contour),
                        onTap: () {
                          WpHaptics.play(WpHaptic.select);
                          setState(() {
                            if (!_chosen.remove(p.username)) {
                              if (_chosen.length < 49) _chosen.add(p.username);
                            }
                          });
                        },
                      ),
                    ),
                ]),
              ],
            ),
      bottom: people == null || people.isEmpty
          ? null
          : SizedBox(
              width: double.infinity,
              child: WpButton.primary(
                haptic: null,
                onPressed: _chosen.isEmpty || _busy ? null : _start,
                child: Text(
                  _chosen.length > 1
                      ? 'Start group (${_chosen.length})'
                      : 'Start chat',
                ),
              ),
            ),
    );
  }
}

class ChatPage extends StatefulWidget {
  const ChatPage({super.key, required this.deps, required this.chat, this.now});
  final AppDeps deps;
  final Chat chat;

  /// How often an open chat looks for new messages when no push wakes it.
  static const checkEvery = Duration(seconds: 20);

  /// The clock, for tests.
  final DateTime Function()? now;

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> with WidgetsBindingObserver {
  List<ChatMessage>? _messages;
  String? _error;
  bool _sending = false;
  bool _fetching = false;
  bool _onScreen = true;
  StreamSubscription<void>? _wake;
  Timer? _tick;
  final _text = TextEditingController();
  final _scroll = ScrollController();

  AppDeps get _d => widget.deps;

  /// Report or block someone else's message. A message is locked and is never sent with the
  /// report; reporting stops messages between you both until you undo it (message stops).
  Future<void> _hold(ChatMessage m) async {
    final a = await showWpActions<int>(
      context,
      title: 'Message from @${m.sender}',
      actions: [
        const WpAction(0, 'Report message', WpIcons.flag),
        WpAction(1, 'Block @${m.sender}', WpIcons.personOff, destructive: true),
      ],
    );
    if (!mounted || a == null) return;
    if (a == 0) {
      await showReport(
        context,
        _d,
        kind: ReportKind.message,
        id: m.id,
        owner: m.sender,
        seen: m.text,
      );
    } else {
      await confirmBlock(context, _d, m.sender);
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _onScreen = state == null || state == AppLifecycleState.resumed;
    // New messages appear while the chat is open: at once when a push arrives, and by a quiet
    // check now and then for phones without push.
    _wake = _d.phone.wakes.listen((_) => _newer());
    _tick = Timer.periodic(ChatPage.checkEvery, (_) {
      if (_onScreen) _newer();
    });
    unawaited(_d.phone.chatOpen(widget.chat.id));
    _load();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _onScreen = state == AppLifecycleState.resumed;
    if (_onScreen) _newer();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _wake?.cancel();
    _tick?.cancel();
    unawaited(_d.phone.chatOpen(null));
    _text.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// Fetches only the messages after the newest one shown and adds them at the bottom.
  Future<void> _newer() async {
    final have = _messages;
    if (_fetching) return;
    // The first load failed (offline, say): each check tries it again instead of stopping.
    if (have == null || _error != null) {
      _fetching = true;
      try {
        await _load();
      } finally {
        _fetching = false;
      }
      return;
    }
    _fetching = true;
    try {
      final after = have.fold<int>(0, (a, m) => m.seq > a ? m.seq : a);
      final fresh = await _d.social.messages(widget.chat, after: after);
      if (!mounted || fresh.isEmpty) return;
      final known = {for (final m in _messages ?? const <ChatMessage>[]) m.id};
      final add = [
        for (final m in fresh)
          if (!known.contains(m.id)) m,
      ];
      if (add.isEmpty) return;
      setState(() => _messages = [...?_messages, ...add]);
      await _d.social.markChatRead(widget.chat, add.last.seq);
    } on SocialException catch (e) {
      // The next check tries again; the messages already shown stay.
      AppLog.add('chat check', e.message);
    } finally {
      _fetching = false;
    }
  }

  Future<void> _load() async {
    try {
      final list = await _d.social.messages(widget.chat);
      if (!mounted) return;
      setState(() {
        _messages = list;
        _error = null;
      });
      if (list.isNotEmpty) {
        await _d.social.markChatRead(widget.chat, list.last.seq);
      }
    } on SocialException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _send() async {
    if (_sending || _text.text.trim().isEmpty) return;
    setState(() => _sending = true);
    try {
      final m = await _d.social.send(widget.chat, _text.text);
      WpHaptics.play(WpHaptic.confirm);
      if (!mounted) return;
      setState(() {
        _messages = [...?_messages, m];
        _text.clear();
      });
    } on SocialException catch (e) {
      WpHaptics.play(WpHaptic.reject);
      if (mounted) _say(context, e.message);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  static String _day(DateTime d, DateTime now) {
    final ago = calendarDays(d, now);
    if (ago == 0) return 'Today';
    if (ago == 1) return 'Yesterday';
    return chatTime(
      d.millisecondsSinceEpoch,
      now: now.add(const Duration(days: 30)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = context.wp;
    final me = _me(_d);
    final others = widget.chat.others(me);
    final list = _messages;
    final now = widget.now?.call() ?? DateTime.now();
    final rows = <Widget>[];
    if (list != null) {
      for (var i = 0; i < list.length; i++) {
        final m = list[i];
        final at = DateTime.fromMillisecondsSinceEpoch(m.createdMs);
        final prev = i == 0 ? null : list[i - 1];
        final prevAt = prev == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(prev.createdMs);
        if (prevAt == null ||
            prevAt.year != at.year ||
            prevAt.month != at.month ||
            prevAt.day != at.day) {
          rows.add(_DaySeparator(_day(at, now)));
        }
        final next = i + 1 < list.length ? list[i + 1] : null;
        // The tail sits on the last bubble of a run from the same person.
        final lastOfRun = next == null || next.sender != m.sender;
        final lastMine = m.mine && !list.skip(i + 1).any((x) => x.mine);
        rows.add(
          _Bubble(
            message: m,
            tail: lastOfRun,
            showName:
                !m.mine &&
                others.length > 1 &&
                (prev == null || prev.sender != m.sender),
            sent: lastMine,
            onHold: m.mine ? null : () => _hold(m),
          ),
        );
      }
    }
    return Scaffold(
      body: SafeArea(
        child: ContentColumn(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(Sp.s, Sp.xs, Sp.l, Sp.xs),
                child: Row(
                  children: [
                    WpIconButton(
                      icon: const Icon(WpIcons.back),
                      tooltip: 'Back to Messages',
                      onPressed: () => Navigator.of(context).maybePop(),
                    ),
                    ChatFace(others: others, size: 44),
                    const SizedBox(width: Sp.m),
                    Expanded(
                      child: Text(
                        widget.chat.title(me),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 28,
                          fontWeight: FontWeight.w800,
                          color: c.ink,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: Sp.m),
                child: DeviceLockedBanner(
                  deps: _d,
                  onOpened: () {
                    setState(() => _messages = null);
                    _load();
                  },
                ),
              ),
              Expanded(
                child: _error != null
                    ? ListView(
                        padding: const EdgeInsets.all(Sp.l),
                        children: [
                          NoticeBanner(
                            _error!,
                            icon: WpIcons.error,
                            tone: PillTone.danger,
                          ),
                        ],
                      )
                    : list == null
                    ? const Center(child: WpSpinner(size: 28))
                    : RefreshIndicator(
                        onRefresh: _load,
                        child: ListView(
                          controller: _scroll,
                          reverse: true,
                          padding: const EdgeInsets.fromLTRB(
                            Sp.m,
                            Sp.s,
                            Sp.m,
                            Sp.s,
                          ),
                          children: [
                            // Reversed so the newest is at the bottom, by the box.
                            for (final r in rows.reversed) r,
                            _EncryptNote(
                              names: others.isEmpty
                                  ? 'the others'
                                  : others.length == 1
                                  ? others.first
                                  : 'the others',
                            ),
                            if (rows.isEmpty)
                              Padding(
                                padding: const EdgeInsets.all(Sp.l),
                                child: Text(
                                  'Say hello. Only the people in this chat can read it.',
                                  textAlign: TextAlign.center,
                                  style: t.textTheme.bodySmall,
                                ),
                              ),
                          ],
                        ),
                      ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(Sp.m, Sp.xs, Sp.m, Sp.s),
                child: Row(
                  children: [
                    Expanded(
                      child: WpTextField(
                        controller: _text,
                        maxLines: 5,
                        minLines: 1,
                        textCapitalization: TextCapitalization.sentences,
                        decoration: InputDecoration(
                          hintText: 'Message',
                          filled: true,
                          fillColor: c.surfaceAlt,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 22,
                            vertical: 16,
                          ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(Rad.pill),
                            borderSide: BorderSide.none,
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(Rad.pill),
                            borderSide: BorderSide.none,
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(Rad.pill),
                            borderSide: BorderSide(color: c.primary, width: 2),
                          ),
                        ),
                        onSubmitted: (_) => _send(),
                      ),
                    ),
                    const SizedBox(width: Sp.s),
                    WpIconButton(
                      icon: Icon(WpIcons.send, color: c.ink, size: 28),
                      tooltip: 'Send',
                      onPressed: _sending ? null : _send,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DaySeparator extends StatelessWidget {
  const _DaySeparator(this.label);
  final String label;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: Sp.m),
    child: Center(
      child: Text(
        label,
        style: TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w700,
          color: context.wp.inkMuted,
        ),
      ),
    ),
  );
}

/// The lock note at the top of a conversation.
class _EncryptNote extends StatelessWidget {
  const _EncryptNote({required this.names});
  final String names;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Sp.s, Sp.s, Sp.s, Sp.s),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
        decoration: BoxDecoration(
          color: c.surfaceAlt,
          borderRadius: BorderRadius.circular(Rad.card),
        ),
        child: Row(
          children: [
            Icon(WpIcons.lockSimple, color: c.inkMuted),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'Messages are end-to-end encrypted. Only you and $names can read them.',
                style: TextStyle(fontSize: 16, color: c.inkMuted),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({
    required this.message,
    required this.tail,
    required this.showName,
    required this.sent,
    this.onHold,
  });

  /// Report or block, for someone else's message.
  final VoidCallback? onHold;
  final ChatMessage message;
  final bool tail;
  final bool showName;

  /// Shown under your latest message: "Sent", never "Seen" (read receipts are off).
  final bool sent;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final mine = message.mine;
    final big = const Radius.circular(26);
    final small = Radius.circular(tail ? 8 : 26);
    final at = DateTime.fromMillisecondsSinceEpoch(message.createdMs);
    final time = '${at.hour}:${at.minute.toString().padLeft(2, '0')}';
    final missing = message.text == null;
    return Padding(
      padding: EdgeInsets.only(bottom: tail ? Sp.s : 2),
      child: Column(
        crossAxisAlignment: mine
            ? CrossAxisAlignment.end
            : CrossAxisAlignment.start,
        children: [
          if (showName)
            Padding(
              padding: const EdgeInsets.only(left: Sp.s, bottom: 2),
              child: Text(
                message.sender,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: c.inkMuted,
                ),
              ),
            ),
          ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: MediaQuery.sizeOf(context).width * 0.75,
            ),
            child: GestureDetector(
              onLongPress: onHold == null
                  ? null
                  : () {
                      WpHaptics.play(WpHaptic.longPress);
                      onHold!();
                    },
              child: Container(
                padding: const EdgeInsets.fromLTRB(18, 12, 18, 12),
                decoration: BoxDecoration(
                  color: mine ? c.primary : c.surfaceAlt,
                  borderRadius: BorderRadius.only(
                    topLeft: big,
                    topRight: big,
                    bottomLeft: mine ? big : small,
                    bottomRight: mine ? small : big,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      message.text ??
                          'This message could not be opened or checked.',
                      style: TextStyle(
                        fontSize: 17,
                        height: 1.3,
                        fontStyle: missing ? FontStyle.italic : null,
                        color: mine ? c.onPrimary : c.ink,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          // The time sits under the last bubble of a run, with "Sent" under your latest.
          if (tail || sent)
            Padding(
              padding: const EdgeInsets.only(top: 4, left: Sp.xs, right: Sp.xs),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(time, style: TextStyle(fontSize: 14, color: c.inkMuted)),
                  if (sent) ...[
                    const SizedBox(width: 8),
                    Icon(WpIcons.check, size: 15, color: c.inkMuted),
                    const SizedBox(width: 3),
                    Text(
                      'Sent',
                      style: TextStyle(fontSize: 14, color: c.inkMuted),
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }
}
