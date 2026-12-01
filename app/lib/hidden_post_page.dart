import 'package:material_ui/material_ui.dart';

import 'community_rules.dart';
import 'deps.dart';
import 'design/wp_controls.dart';
import 'design/wp_icons.dart';
import 'design/wp_layout.dart';
import 'design/wp_loading.dart';
import 'social_service.dart';
import 'theme.dart';

/// "Your post was hidden" (mock-ups approved 2026-11-16 and 2026-11-17): which item, the rule and
/// how it was decided (EU DSA article 17: a statement of reasons), what a warning means for the
/// account, and a second look. Opened from the notification; [target] is "kind:id" (a post,
/// comment, route, segment, effort, challenge, profile, club, event or a messages case).
class HiddenPostPage extends StatefulWidget {
  const HiddenPostPage({super.key, required this.deps, required this.target});
  final AppDeps deps;
  final String target;

  @override
  State<HiddenPostPage> createState() => _HiddenPostPageState();
}

class _HiddenPostPageState extends State<HiddenPostPage> {
  ModStanding? _standing;
  bool _loading = true;
  bool _busy = false;
  String? _error;

  /// What the second look said: "restored", "kept" or "waiting".
  String? _outcome;
  bool _deleted = false;

  (String, String) get _item {
    final i = widget.target.indexOf(':');
    return i < 0 ? ('post', widget.target) : (widget.target.substring(0, i), widget.target.substring(i + 1));
  }

  Strike? get _strike {
    final (kind, id) = _item;
    for (final s in _standing?.strikes ?? const <Strike>[]) {
      if (s.kind == kind && s.id == id) return s;
    }
    return null;
  }

  HiddenItem? get _hidden {
    final (kind, id) = _item;
    for (final h in _standing?.hidden ?? const <HiddenItem>[]) {
      if (h.kind == kind && h.id == id) return h;
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final s = await widget.deps.social.standing();
      if (mounted) setState(() => _standing = s);
    } on SocialException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _appeal() async {
    final (kind, id) = _item;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final o = await widget.deps.social.appeal(kind, id);
      if (mounted) setState(() => _outcome = o);
    } on SocialException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete() async {
    final (_, id) = _item;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.deps.social.deletePostId(id);
      if (mounted) setState(() => _deleted = true);
    } on SocialException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  static String _day(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${d.day} ${_months[d.month - 1]}';
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = context.wp;
    final strike = _strike;
    final hidden = _hidden;
    final kind = _item.$1;
    final word = itemWord(kind);
    final rule = strike?.rule ?? hidden?.rule;
    final decided = strike?.decided ?? hidden?.decided;
    final warned = strike != null || (hidden?.strike ?? false);
    final count = _standing?.strikes.length ?? 0;
    if (_loading) return const WpPage(title: 'Notifications', body: Center(child: WpLoading()));
    final title = _deleted
        ? 'Your $word is deleted'
        : switch (kind) {
            'profile' => 'Your profile photos and bio were cleared',
            'messages' => 'You got a warning for your messages',
            _ => 'Your $word was hidden',
          };
    final what = switch (kind) {
      'profile' => 'Members reported your profile. Your name stays; your photos, cover and bio were taken off.',
      'messages' => 'Several members reported messages you sent them. Nobody read them: messages are locked.',
      'club' => 'Members reported your club. Only its members can see it now, and nobody new can join.',
      'event' => 'Members reported your event. Nobody can see it now but you.',
      _ when decided == 'hold' => "Your $word was reported for a child's safety. Nobody can see it now but you.",
      _ => 'Members reported your $word as breaking the community rules. Nobody can see it now but you.',
    };
    final lines = <String>[
      if (!warned) 'This gives no warning. Nothing else changes for your account.',
      if (warned)
        switch (count) {
          <= 1 => 'This is your first warning. Nothing else changes.',
          2 => 'This is your second warning: your new posts go to followers only for a week.',
          3 => 'This is your third warning: one post a day for two weeks.',
          _ => 'With four warnings, the account is paused until one of them stops counting.',
        },
      if (strike != null) 'It stops counting on ${_day(strike.endsMs)}, 90 days after it was given.',
      if (warned && count <= 1) 'A second warning before then limits your posts to followers for a week.',
    ];
    final until = strike?.appealUntilMs ?? hidden?.appealUntilMs;
    final canDelete = kind == 'post';
    final back = warned ? ', the warning goes with it' : '';
    return WpPage(
      title: 'Notifications',
      body: ListView(
        padding: const EdgeInsets.fromLTRB(Sp.l, Sp.s, Sp.l, Sp.xl),
        children: [
          Container(
            padding: const EdgeInsets.all(Sp.l),
            decoration: BoxDecoration(
              color: Color.alphaBlend(c.warning.withValues(alpha: 0.18), c.surface),
              borderRadius: BorderRadius.circular(Rad.card),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(WpIcons.eye, color: c.ink),
                    const SizedBox(width: Sp.s),
                    Expanded(
                      child: Semantics(
                        header: true,
                        child: Text(
                          title,
                          style: t.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800, color: c.ink),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: Sp.s),
                Text(what, style: t.textTheme.bodyMedium?.copyWith(color: c.ink)),
                const SizedBox(height: Sp.s),
                Text.rich(
                  TextSpan(
                    children: [
                      const TextSpan(text: 'Rule: ', style: TextStyle(fontWeight: FontWeight.w700)),
                      TextSpan(text: '${ruleName(rule)} (from the community rules).'),
                    ],
                  ),
                  style: t.textTheme.bodyMedium?.copyWith(color: c.ink),
                ),
                const SizedBox(height: Sp.xs),
                Text.rich(
                  TextSpan(
                    children: [
                      const TextSpan(text: 'How it was decided: ', style: TextStyle(fontWeight: FontWeight.w700)),
                      TextSpan(text: decidedWords(decided, what: word)),
                    ],
                  ),
                  style: t.textTheme.bodyMedium?.copyWith(color: c.ink),
                ),
                WpButton.text(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(builder: (_) => const CommunityRulesPage()),
                  ),
                  child: const Text('Read the community rules'),
                ),
              ],
            ),
          ),
          const SizedBox(height: Sp.l),
          const WpGroupLabel('What it means for your account'),
          WpGroup([for (final l in lines) WpGroupRow(l)]),
          const SizedBox(height: Sp.l),
          const WpGroupLabel('Think it is a mistake?'),
          Text(
            switch (_outcome) {
              'restored' => warned ? 'Your $word is back, and the warning is gone.' : 'Your $word is back.',
              'kept' => warned
                  ? 'Long-standing members reported it too, so it stays. The warning stops counting on its own.'
                  : 'Long-standing members reported it too, so it stays.',
              'waiting' => 'The second look can be asked once the report has been settled. Try again in a few days.',
              _ when until != null =>
                "Ask for a second look. It is automatic too: only long-standing members' reports count then. If the $word is put back$back. You can ask until ${_day(until)}.",
              _ when strike == null && hidden == null => 'There is nothing to appeal here any more.',
              _ => 'This was appealed already, or the time to appeal has passed.',
            },
            style: t.textTheme.bodyMedium?.copyWith(color: c.inkMuted),
          ),
          if (_error != null) ...[
            const SizedBox(height: Sp.s),
            Text(_error!, style: t.textTheme.bodySmall?.copyWith(color: c.danger)),
          ],
          const SizedBox(height: Sp.xl),
          if (_outcome == null && until != null && !_deleted)
            WpButton.primary(
              onPressed: _busy ? null : _appeal,
              child: const Text('Ask for a second look'),
            ),
          if (canDelete && !_deleted && _outcome != 'restored') ...[
            const SizedBox(height: Sp.s),
            WpButton.secondary(
              onPressed: _busy ? null : _delete,
              child: Text('Delete the $word'),
            ),
          ],
        ],
      ),
    );
  }
}
