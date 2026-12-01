import 'erase_phone.dart';

import 'dart:async';
import 'dart:math';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'account_service.dart';
import 'community_rules.dart';
import 'deps.dart';
import 'diagnostics.dart';
import 'privacy_policy_page.dart';
import 'secret_screen.dart';
import 'device_screens.dart';
import 'passkey_screens.dart';
import 'sync_service.dart';
import 'design/components.dart';
import 'design/wp_controls.dart';
import 'design/wp_icons.dart';
import 'design/wp_layout.dart';
import 'design/wp_overlays.dart';
import 'theme.dart';

// Account screens (docs/design/wireframes/account-screens.html): Sign in, Recovery key,
// Recover account and Account. Everything secret happens in the Rust core; these screens only
// collect what is typed and show what happened, in plain words.

const _serverFacts =
    'The server holds your username, a record that checks your password without containing it, '
    'and your keys in encrypted form, which it cannot open. Like any server, it receives your '
    'internet address when you connect, and does not keep it.\n\n'
    'It cannot see your password, your recovery key, or your activities. Your activities are '
    'backed up only if you say yes, and are locked on your phone before they are sent.';

String _strengthWord(int level) => switch (level) {
  0 => 'Choose a password of at least $minPasswordLength characters.',
  1 => 'Too short. Use at least $minPasswordLength characters.',
  2 => 'Fair. Longer is stronger.',
  3 => 'Strong. Passwords cannot be reset, so choose one you will remember.',
  _ =>
    'Very strong. Passwords cannot be reset, so choose one you will remember.',
};

/// "Just now", "5 min ago", "2 h ago", "3 days ago".
String agoText(DateTime then, DateTime now) {
  final d = now.difference(then);
  if (d.inSeconds < 45) return 'Just now';
  if (d.inMinutes < 60) return '${d.inMinutes < 1 ? 1 : d.inMinutes} min ago';
  if (d.inHours < 24) return '${d.inHours} h ago';
  final days = d.inDays;
  return days == 1 ? 'Yesterday' : '$days days ago';
}

void _message(BuildContext context, String m) => ScaffoldMessenger.of(context)
  ..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(content: Text(m)));

/// A password box with a Show / Hide toggle.
class _PasswordField extends StatefulWidget {
  const _PasswordField({
    required this.controller,
    required this.label,
    this.error,
    this.enabled = true,
    this.newPassword = false,
    this.action = TextInputAction.done,
    this.onChanged,
    this.onSubmitted,
  });
  final TextEditingController controller;
  final String label;
  final String? error;
  final bool enabled;
  final bool newPassword;
  final TextInputAction action;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  @override
  State<_PasswordField> createState() => _PasswordFieldState();
}

class _PasswordFieldState extends State<_PasswordField> {
  bool _shown = false;

  @override
  Widget build(BuildContext context) => WpTextField(
    controller: widget.controller,
    obscureText: !_shown,
    enabled: widget.enabled,
    textInputAction: widget.action,
    onChanged: widget.onChanged,
    onSubmitted: widget.onSubmitted,
    keyboardType: TextInputType.visiblePassword,
    autofillHints: [
      widget.newPassword ? AutofillHints.newPassword : AutofillHints.password,
    ],
    decoration: InputDecoration(
      labelText: widget.label,
      errorText: widget.error,
      errorMaxLines: 3,
      suffixIcon: Padding(
        padding: const EdgeInsets.only(right: Sp.m),
        child: InkWell(
          onTap: widget.enabled ? () => setState(() => _shown = !_shown) : null,
          child: Semantics(
            button: true,
            label: _shown ? 'Hide password' : 'Show password',
            child: Center(
              widthFactor: 1,
              child: Text(
                _shown ? 'Hide' : 'Show',
                style: Theme.of(context).textTheme.labelLarge
                    ?.copyWith(color: context.wp.primary),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// The button label while the app waits for the server.
Widget _working(String label) => Row(
  mainAxisSize: MainAxisSize.min,
  children: [
    const WpSpinner(),
    const SizedBox(width: Sp.s),
    Text(label),
  ],
);

// ---------------------------------------------------------------------------------------------
// Sign in
// ---------------------------------------------------------------------------------------------

class SignInPage extends StatefulWidget {
  const SignInPage({super.key, required this.deps});
  final AppDeps deps;

  @override
  State<SignInPage> createState() => _SignInPageState();
}

class _SignInPageState extends State<SignInPage> {
  final _user = TextEditingController();
  final _pass = TextEditingController();
  final _invite = TextEditingController();

  /// Shown when the server joins by invitation (asked once), or after it says a code is needed.
  bool _needsInvite = false;
  String? _inviteError;
  bool _create = false;
  bool _busy = false;

  /// Year of birth and the rules agreed to (Create account). The year is checked here on the
  /// phone and never sent or kept; once it says too young, it stays so while the page is open.
  int? _birthYear;
  bool _rulesAgreed = false;
  String? _ageError;
  bool _tooYoung = false;

  /// The age needed where this phone is set to be (community_rules.dart).
  int get _minimumAge => minimumAgeFor(PlatformDispatcher.instance.locale.countryCode);

  /// Shown once the phone and the server both take passkeys; [_viaPasskey] while one is used.
  bool _passkeys = false;
  bool _viaPasskey = false;
  String? _userError;
  String? _passError;
  String? _notice;
  int _wait = 0;
  Timer? _tick;

  AccountService get _a => widget.deps.account;

  @override
  void dispose() {
    _tick?.cancel();
    _user.dispose();
    _pass.dispose();
    _invite.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _a.registration().then((v) {
      if (mounted && v == 'invite') setState(() => _needsInvite = true);
    });
    _a.passkeysSupported().then((v) {
      if (mounted && v) setState(() => _passkeys = true);
    });
  }

  Future<void> _passkey() async {
    if (_busy || _wait > 0) return;
    setState(() {
      _userError = _passError = _notice = null;
      _busy = true;
      _viaPasskey = true;
    });
    try {
      await _a.logInWithPasskey();
      if (!mounted) return;
      Navigator.of(context).pop();
    } on AccountException catch (e) {
      if (!mounted) return;
      if (e.problem == AccountProblem.tooMany) {
        _startWait(e.retryAfterS ?? 30);
      } else if (e.problem != AccountProblem.passkeyCancelled) {
        setState(() => _notice = e.message);
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _viaPasskey = false;
        });
      }
    }
  }

  bool get _filled =>
      _user.text.trim().isNotEmpty &&
      _pass.text.isNotEmpty &&
      (!_create || !_needsInvite || _invite.text.trim().isNotEmpty) &&
      (!_create || (_birthYear != null && _rulesAgreed && !_tooYoung));

  Future<void> _pickYear() async {
    final now = DateTime.now().year;
    final picked = await showWpChoiceSheet<int?>(
      context,
      title: 'Year you were born',
      options: [for (var y = now - 5; y >= now - 100; y--) (y, '$y')],
      selected: _birthYear,
    );
    if (picked != null && mounted) {
      setState(() {
        _birthYear = picked;
        _ageError = null;
      });
    }
  }

  void _startWait(int seconds) {
    _tick?.cancel();
    setState(() => _wait = seconds);
    _tick = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return t.cancel();
      setState(() => _wait--);
      if (_wait <= 0) t.cancel();
    });
  }

  Future<void> _submit() async {
    if (_busy || _wait > 0 || !_filled) return;
    setState(() {
      _userError = null;
      _passError = null;
      _notice = null;
    });
    if (_create) {
      if (normalizeUsername(_user.text) == null) {
        return setState(() => _userError = usernameRule);
      }
      if (_pass.text.length < minPasswordLength) {
        return setState(() => _passError = _strengthWord(1));
      }
      final year = _birthYear;
      if (year == null || !oldEnough(year, DateTime.now(), _minimumAge)) {
        return setState(() {
          _tooYoung = true;
          _ageError = 'Waypoint is for people $_minimumAge and older. You cannot make an account yet.';
        });
      }
    }
    setState(() => _busy = true);
    try {
      if (_create) {
        final offer = await _a.createAccount(
          _user.text,
          _pass.text,
          invite: _needsInvite ? _invite.text : null,
        );
        if (!mounted) return;
        await Navigator.of(context).pushReplacement(
          MaterialPageRoute<void>(
            builder: (_) => RecoveryKeyPage(
              deps: widget.deps,
              offer: offer,
              title: 'Recovery key',
              intro: 'If you forget your password, this key is the only way to restore your account. Waypoint cannot reset it for you.',
            ),
          ),
        );
      } else {
        await _a.logIn(_user.text, _pass.text);
        if (!mounted) return;
        Navigator.of(context).pop();
      }
    } on AccountException catch (e) {
      if (!mounted) return;
      switch (e.problem) {
        case AccountProblem.badUsername || AccountProblem.nameTaken:
          setState(() => _userError = e.message);
        case AccountProblem.wrongLogin || AccountProblem.emptyPassword:
          setState(() => _passError = e.message);
        case AccountProblem.inviteNeeded:
          setState(() {
            _needsInvite = true;
            _inviteError = e.message;
          });
        case AccountProblem.tooMany:
          _startWait(e.retryAfterS ?? 30);
        default:
          setState(() => _notice = e.message);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = context.wp;
    final label = _create ? 'Create account' : 'Sign in';
    final action = WpButton.primary(
      onPressed: _filled && !_busy && _wait == 0 ? _submit : null,
      child: _busy && !_viaPasskey
          ? _working(_create ? 'Creating account' : 'Logging in')
          : Text(_wait > 0 ? 'Try again in ${_clockText(_wait)}' : label),
    );
    return WpPage(
      title: 'Sign in',
      header: const WpBrandMark(),
      // Create account: the button stays above the keyboard, outside the scrolling part.
      bottom: _create ? SizedBox(width: double.infinity, child: action) : null,
      body: AutofillGroup(
        child: WpFormBody(
          bottom: _create
              ? const []
              : [
                  Text(
                    'Your activities are encrypted on this device before upload.',
                    textAlign: TextAlign.center,
                    style: t.textTheme.bodySmall?.copyWith(color: c.inkMuted),
                  ),
                  Center(
                    child: WpButton.text(
                      onPressed: () => showWpSheet<void>(
                        context,
                        tall: true,
                        builder: (_) => const _FactsSheet(),
                      ),
                      child: const Text('What the server can see'),
                    ),
                  ),
                ],
          children: [
            WpSegmented<bool>(
              pill: true,
              segments: const [
                WpSegment(false, 'Sign in'),
                WpSegment(true, 'Create account'),
              ],
              selected: _create,
              onChanged: _busy
                  ? (_) {}
                  : (v) => setState(() {
                      _create = v;
                      _userError = _passError = _notice = null;
                    }),
            ),
            const SizedBox(height: Sp.l),
            if (_notice != null) ...[
              NoticeBanner(_notice!),
              const SizedBox(height: Sp.l),
            ],
            WpTextField(
              controller: _user,
              enabled: !_busy,
              autocorrect: false,
              enableSuggestions: false,
              keyboardType: TextInputType.visiblePassword,
              textInputAction: TextInputAction.next,
              autofillHints: const [AutofillHints.username],
              onChanged: (_) => setState(() => _userError = null),
              decoration: InputDecoration(
                labelText: 'Username',
                helperText: _create ? usernameRule : null,
                helperMaxLines: 2,
                errorText: _userError,
                errorMaxLines: 3,
              ),
            ),
            const SizedBox(height: Sp.m),
            _PasswordField(
              controller: _pass,
              label: 'Password',
              error: _passError,
              enabled: !_busy,
              newPassword: _create,
              onChanged: (_) => setState(() => _passError = null),
              onSubmitted: (_) => _submit(),
            ),
            if (_create) ...[
              const SizedBox(height: Sp.m),
              WpStrengthMeter(
                level: passwordStrength(_pass.text),
                label: _strengthWord(passwordStrength(_pass.text)),
              ),
              if (_needsInvite) ...[
                const SizedBox(height: Sp.l),
                WpTextField(
                  controller: _invite,
                  enabled: !_busy,
                  autocorrect: false,
                  enableSuggestions: false,
                  textCapitalization: TextCapitalization.characters,
                  onChanged: (_) => setState(() => _inviteError = null),
                  decoration: InputDecoration(
                    labelText: 'Invite code',
                    hintText: 'ABCD-EFGH-JKMN',
                    helperText: 'This server joins by invitation. Ask the person who runs it for a code.',
                    helperMaxLines: 2,
                    errorText: _inviteError,
                    errorMaxLines: 3,
                  ),
                ),
              ],
              const SizedBox(height: Sp.l),
              const WpGroupLabel('Before you join'),
              WpFieldBox(
                label: 'Year you were born',
                value: _birthYear?.toString() ?? 'Choose a year',
                onTap: _busy || _tooYoung ? null : _pickYear,
              ),
              const SizedBox(height: Sp.xs),
              Text(
                _ageError ?? 'Checked on this phone only, and never sent or kept. Waypoint is for people 13 and older, or 16 where the law asks it.',
                style: t.textTheme.bodySmall?.copyWith(
                  color: _ageError == null ? c.inkMuted : t.colorScheme.error,
                ),
              ),
              const SizedBox(height: Sp.s),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  WpCheckbox(
                    value: _rulesAgreed,
                    semanticLabel: 'I agree to the terms and the community rules',
                    onChanged: _busy ? null : (v) => setState(() => _rulesAgreed = v),
                  ),
                  Expanded(
                    child: Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        // Google Play asks members to accept terms before they post; the
                        // privacy policy is information, so it is linked below, not agreed to.
                        Text('I agree to the ', style: t.textTheme.bodyMedium),
                        WpButton.text(
                          onPressed: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(builder: (_) => const PrivacyPolicyPage.terms()),
                          ),
                          child: const Text('terms'),
                        ),
                        Text(' and the ', style: t.textTheme.bodyMedium),
                        WpButton.text(
                          onPressed: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(builder: (_) => const CommunityRulesPage()),
                          ),
                          child: const Text('community rules'),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text('The ', style: t.textTheme.bodySmall?.copyWith(color: c.inkMuted)),
                  WpButton.text(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(builder: (_) => const PrivacyPolicyPage()),
                    ),
                    child: const Text('privacy policy'),
                  ),
                  Text(
                    ' says what stays on your phone and what reaches the server. Backing up your workouts and heart rate is asked about separately.',
                    style: t.textTheme.bodySmall?.copyWith(color: c.inkMuted),
                  ),
                ],
              ),
            ] else
              Align(
                alignment: Alignment.centerRight,
                child: WpButton.text(
                  onPressed: _busy
                      ? null
                      : () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => RecoverPage(deps: widget.deps),
                          ),
                        ),
                  child: const Text('Forgot password?'),
                ),
              ),
            if (!_create)
              Align(
                alignment: Alignment.centerRight,
                child: WpButton.text(
                  onPressed: _busy
                      ? null
                      : () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => PairShowPage(deps: widget.deps),
                          ),
                        ),
                  child: const Text('Sign in with another device'),
                ),
              ),
            if (!_create) ...[const SizedBox(height: Sp.l), action],
            // Passkeys instead of Google or Apple sign-in: they also unlock the data, and tell
            // no one else when you sign in (docs/adr/0012-passkeys.md).
            if (!_create && _passkeys) ...[
              const SizedBox(height: Sp.xl),
              Row(
                children: [
                  Expanded(child: Divider(color: c.contour, height: 1)),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: Sp.m),
                    child: Text(
                      'or',
                      style: t.textTheme.bodySmall?.copyWith(color: c.inkMuted),
                    ),
                  ),
                  Expanded(child: Divider(color: c.contour, height: 1)),
                ],
              ),
              const SizedBox(height: Sp.m),
              WpButton.secondaryIcon(
                onPressed: _busy || _wait > 0 ? null : _passkey,
                icon: const Icon(WpIcons.key),
                label: _viaPasskey
                    ? _working('Waiting for your passkey')
                    : const Text('Sign in with a passkey'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

String _clockText(int seconds) =>
    '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';

class _FactsSheet extends StatelessWidget {
  const _FactsSheet();

  @override
  Widget build(BuildContext context) => SafeArea(
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.l),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'What the server can see',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: Sp.m),
          Text(_serverFacts, style: Theme.of(context).textTheme.bodyMedium),
        ],
      ),
    ),
  );
}

// ---------------------------------------------------------------------------------------------
// Recovery key
// ---------------------------------------------------------------------------------------------

/// Letters that look alike are read the same, as in the recovery key's own text format.
String _crockford(String s) {
  final up = s.toUpperCase().replaceAll(RegExp(r'[^0-9A-Z]'), '');
  return up.replaceAll('O', '0').replaceAll('I', '1').replaceAll('L', '1');
}

/// Shows a new recovery key once and asks for three groups back, so a key that was never
/// written down is noticed. Leaving needs Done or an explicit Skip.
class RecoveryKeyPage extends StatefulWidget {
  const RecoveryKeyPage({
    super.key,
    required this.deps,
    required this.offer,
    required this.title,
    required this.intro,
    this.random,
  });
  final AppDeps deps;
  final RecoveryOffer offer;
  final String title;
  final String intro;

  /// Chooses which groups to ask for; tests pass a seeded one.
  final Random? random;

  @override
  State<RecoveryKeyPage> createState() => _RecoveryKeyPageState();
}

class _RecoveryKeyPageState extends State<RecoveryKeyPage> {
  late final List<String> _groups = widget.offer.text.split('-');
  late final List<int> _asked = _pick();
  late final List<TextEditingController> _typed = [
    for (var i = 0; i < 3; i++) TextEditingController(),
  ];
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    SecretScreen.hold(widget.deps.backend);
  }

  List<int> _pick() {
    final r = widget.random ?? Random.secure();
    final all = List<int>.generate(_groups.length, (i) => i)..shuffle(r);
    return all.take(3).toList()..sort();
  }

  @override
  void dispose() {
    SecretScreen.release(widget.deps.backend);
    for (final c in _typed) {
      c.dispose();
    }
    super.dispose();
  }

  bool get _allRight {
    for (var i = 0; i < 3; i++) {
      if (_crockford(_typed[i].text) != _crockford(_groups[_asked[i]])) {
        return false;
      }
    }
    return true;
  }

  Future<void> _finish({required bool confirmed}) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.deps.account.keepRecoveryKey(
        widget.offer,
        confirmed: confirmed,
      );
      if (!mounted) return;
      Navigator.of(context).popUntil((r) => r.isFirst);
    } on AccountException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _skip() async {
    final skip = await showWpSheet<bool>(
      context,
      tall: true,
      builder: (_) => const _SkipSheet(),
    );
    if (skip == true) await _finish(confirmed: false);
  }

  Future<void> _copy() async {
    final b = widget.deps.backend;
    try {
      await b.copySensitive(widget.offer.text);
      if (mounted) {
        _message(
          context,
          'Copied. It is cleared from the clipboard after a minute.',
        );
      }
    } on Object catch (e) {
      AppLog.add('copy recovery key', e);
      if (mounted) _message(context, 'Could not copy. Try again.');
    }
  }

  Future<void> _save() async {
    try {
      final done = await widget.deps.backend.saveText(
        'waypoint-recovery-key.txt',
        'Waypoint recovery key\n\n${widget.offer.text}\n\n'
            'Keep this file somewhere safe, away from this phone. Anyone with the key and your username can reset your password.\n',
      );
      if (done && mounted) _message(context, 'Saved.');
    } on Object catch (e) {
      AppLog.add('save recovery key', e);
      if (mounted) _message(context, 'Could not save the file. Try again.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = context.wp;
    return PopScope(
      canPop: false,
      child: Scaffold(
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: WpFormBody(
                padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.xl),
                bottom: [
                  Center(
                    child: WpButton.text(
                      onPressed: _busy ? null : _skip,
                      child: const Text('Skip'),
                    ),
                  ),
                  const SizedBox(height: Sp.s),
                  WpButton.primary(
                    onPressed: _allRight && !_busy
                        ? () => _finish(confirmed: true)
                        : null,
                    child: _busy ? _working('Saving') : const Text('Done'),
                  ),
                ],
                children: [
                  WpLargeTitle(
                    widget.title,
                    padding: const EdgeInsets.fromLTRB(Sp.xs, Sp.l, 0, Sp.m),
                  ),
                  Text(widget.intro, style: t.textTheme.bodyMedium),
                  const SizedBox(height: Sp.l),
                  Container(
                    padding: const EdgeInsets.all(Sp.l),
                    decoration: c.card(),
                    child: Wrap(
                      spacing: Sp.m,
                      runSpacing: Sp.s,
                      children: [
                        for (var i = 0; i < _groups.length; i++)
                          Semantics(
                            label:
                                'Group ${i + 1}: ${_groups[i].split('').join(' ')}',
                            excludeSemantics: true,
                            child: SizedBox(
                              width: 88,
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerLeft,
                                child: Row(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.baseline,
                                  textBaseline: TextBaseline.alphabetic,
                                  children: [
                                    SizedBox(
                                      width: 20,
                                      child: Text(
                                        '${i + 1}',
                                        style: t.textTheme.labelSmall?.copyWith(
                                          color: c.inkMuted,
                                        ),
                                      ),
                                    ),
                                    Text(
                                      _groups[i],
                                      style: TextStyle(
                                        fontFamily: 'monospace',
                                        fontSize: 17,
                                        fontWeight: FontWeight.w700,
                                        color: _asked.contains(i)
                                            ? c.primary
                                            : c.ink,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: Sp.m),
                  Row(
                    children: [
                      Expanded(
                        child: WpButton.secondary(
                          onPressed: _copy,
                          child: const Text('Copy'),
                        ),
                      ),
                      const SizedBox(width: Sp.s),
                      Expanded(
                        child: WpButton.secondary(
                          onPressed: _save,
                          child: const Text('Save to file'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: Sp.xl),
                  WpGroupLabel(
                    'Confirm groups ${_asked.map((i) => i + 1).join(', ')}',
                  ),
                  const SizedBox(height: Sp.s),
                  Row(
                    children: [
                      for (var i = 0; i < 3; i++) ...[
                        if (i > 0) const SizedBox(width: Sp.s),
                        Expanded(
                          child: WpTextField(
                            controller: _typed[i],
                            enabled: !_busy,
                            autocorrect: false,
                            enableSuggestions: false,
                            textCapitalization: TextCapitalization.characters,
                            textInputAction: i == 2
                                ? TextInputAction.done
                                : TextInputAction.next,
                            style: const TextStyle(fontFamily: 'monospace'),
                            inputFormatters: [
                              LengthLimitingTextInputFormatter(5),
                            ],
                            onChanged: (v) {
                              setState(() {});
                              if (v.length == 5 && i < 2) {
                                FocusScope.of(context).nextFocus();
                              }
                            },
                            decoration: InputDecoration(
                              labelText: 'Group ${_asked[i] + 1}',
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: Sp.m),
                    NoticeBanner(_error!),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SkipSheet extends StatefulWidget {
  const _SkipSheet();

  @override
  State<_SkipSheet> createState() => _SkipSheetState();
}

class _SkipSheetState extends State<_SkipSheet> {
  bool _understood = false;

  @override
  Widget build(BuildContext context) => SafeArea(
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.l),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Skip confirmation?',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: Sp.s),
          Text(
            'Without this key, a forgotten password means your activities cannot be recovered by anyone.',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
          const SizedBox(height: Sp.s),
          WpCheckRow(
            label: 'I understand my data will be lost if I forget my password.',
            value: _understood,
            onChanged: (v) => setState(() => _understood = v),
          ),
          const SizedBox(height: Sp.m),
          WpButton.primary(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Return to key'),
          ),
          const SizedBox(height: Sp.s),
          WpButton.secondary(
            onPressed: _understood
                ? () => Navigator.of(context).pop(true)
                : null,
            child: const Text('Skip'),
          ),
        ],
      ),
    ),
  );
}

// ---------------------------------------------------------------------------------------------
// Recover account
// ---------------------------------------------------------------------------------------------

/// Tidies a typed or pasted recovery key into groups of five, upper case, joined by dashes.
class RecoveryKeyFormatter extends TextInputFormatter {
  static const maxChars = 55;

  /// The key as it should appear for whatever was entered.
  static String tidy(String raw) {
    final clean = raw.toUpperCase().replaceAll(RegExp(r'[^0-9A-Z]'), '');
    final chars = clean.length > maxChars
        ? clean.substring(0, maxChars)
        : clean;
    final out = StringBuffer();
    for (var i = 0; i < chars.length; i++) {
      if (i > 0 && i % 5 == 0) out.write('-');
      out.write(chars[i]);
    }
    return out.toString();
  }

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final text = tidy(newValue.text);
    return TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }
}

class RecoverPage extends StatefulWidget {
  const RecoverPage({super.key, required this.deps});
  final AppDeps deps;

  @override
  State<RecoverPage> createState() => _RecoverPageState();
}

class _RecoverPageState extends State<RecoverPage> {
  final _user = TextEditingController();
  final _key = TextEditingController();
  final _pass = TextEditingController();
  bool _busy = false;
  String? _userError;
  String? _keyError;
  String? _passError;
  String? _notice;
  int _wait = 0;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    // The recovery key is typed here in full: kept off screenshots, as where it is shown.
    SecretScreen.hold(widget.deps.backend);
  }

  @override
  void dispose() {
    SecretScreen.release(widget.deps.backend);
    _tick?.cancel();
    _user.dispose();
    _key.dispose();
    _pass.dispose();
    super.dispose();
  }

  bool get _filled =>
      _user.text.trim().isNotEmpty &&
      _key.text.isNotEmpty &&
      _pass.text.isNotEmpty;

  void _startWait(int seconds) {
    _tick?.cancel();
    setState(() => _wait = seconds);
    _tick = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return t.cancel();
      setState(() => _wait--);
      if (_wait <= 0) t.cancel();
    });
  }

  Future<void> _submit() async {
    if (_busy || _wait > 0 || !_filled) return;
    setState(() {
      _userError = _keyError = _passError = _notice = null;
    });
    if (normalizeUsername(_user.text) == null) {
      return setState(() => _userError = usernameRule);
    }
    if (_pass.text.length < minPasswordLength) {
      return setState(() => _passError = _strengthWord(1));
    }
    setState(() => _busy = true);
    try {
      final offer = await widget.deps.account.recover(
        _user.text,
        _key.text,
        _pass.text,
      );
      if (!mounted) return;
      await Navigator.of(context).pushReplacement(
        MaterialPageRoute<void>(
          builder: (_) => RecoveryKeyPage(
            deps: widget.deps,
            offer: offer,
            title: 'New recovery key',
            intro: 'You are back in, and your activities are all here. Your old key no longer works. Save this new one.',
          ),
        ),
      );
    } on AccountException catch (e) {
      if (!mounted) return;
      switch (e.problem) {
        case AccountProblem.recoveryKeyTypo || AccountProblem.recoveryRefused:
          setState(() => _keyError = e.message);
        case AccountProblem.badUsername:
          setState(() => _userError = e.message);
        case AccountProblem.tooMany:
          _startWait(e.retryAfterS ?? 30);
        default:
          setState(() => _notice = e.message);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => WpPage(
    title: 'Recover account',
    body: AutofillGroup(
      child: WpFormBody(
        bottom: [
          Text(
            'Your activities are kept. All devices are signed out and a new recovery key is issued.',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(color: context.wp.inkMuted),
          ),
          const SizedBox(height: Sp.m),
          WpButton.primary(
            onPressed: _filled && !_busy && _wait == 0 ? _submit : null,
            child: _busy
                ? _working('Recovering')
                : Text(
                    _wait > 0
                        ? 'Try again in ${_clockText(_wait)}'
                        : 'Recover account',
                  ),
          ),
        ],
        children: [
          if (_notice != null) ...[
            NoticeBanner(_notice!),
            const SizedBox(height: Sp.l),
          ],
          WpTextField(
            controller: _user,
            enabled: !_busy,
            autocorrect: false,
            enableSuggestions: false,
            keyboardType: TextInputType.visiblePassword,
            textInputAction: TextInputAction.next,
            autofillHints: const [AutofillHints.username],
            onChanged: (_) => setState(() => _userError = null),
            decoration: InputDecoration(
              labelText: 'Username',
              errorText: _userError,
              errorMaxLines: 3,
            ),
          ),
          const SizedBox(height: Sp.m),
          WpTextField(
            controller: _key,
            enabled: !_busy,
            autocorrect: false,
            enableSuggestions: false,
            minLines: 2,
            maxLines: 3,
            keyboardType: TextInputType.visiblePassword,
            textCapitalization: TextCapitalization.characters,
            textInputAction: TextInputAction.next,
            style: const TextStyle(fontFamily: 'monospace'),
            inputFormatters: [RecoveryKeyFormatter()],
            onChanged: (_) => setState(() => _keyError = null),
            decoration: InputDecoration(
              labelText: 'Recovery key',
              helperText: 'Spaces, dashes and letter case are ignored.',
              errorText: _keyError,
              errorMaxLines: 3,
            ),
          ),
          const SizedBox(height: Sp.m),
          _PasswordField(
            controller: _pass,
            label: 'New password',
            error: _passError,
            enabled: !_busy,
            newPassword: true,
            onChanged: (_) => setState(() => _passError = null),
            onSubmitted: (_) => _submit(),
          ),
          const SizedBox(height: Sp.m),
          WpStrengthMeter(
            level: passwordStrength(_pass.text),
            label: _strengthWord(passwordStrength(_pass.text)),
          ),
        ],
      ),
    ),
  );
}

// ---------------------------------------------------------------------------------------------
// Account
// ---------------------------------------------------------------------------------------------

class AccountPage extends StatefulWidget {
  const AccountPage({super.key, required this.deps});
  final AppDeps deps;

  @override
  State<AccountPage> createState() => _AccountPageState();
}

class _AccountPageState extends State<AccountPage> {
  AccountService get _a => widget.deps.account;
  bool _passkeys = false;

  @override
  void initState() {
    super.initState();
    _a.addListener(_changed);
    widget.deps.sync.addListener(_changed);
    _a.passkeysSupported().then((v) {
      if (mounted && v) setState(() => _passkeys = true);
    });
  }

  @override
  void dispose() {
    _a.removeListener(_changed);
    widget.deps.sync.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    // The sign-in ended (here, or from somewhere else): nothing is left to show. This page's own
    // route is removed, not whatever is on top, because a sheet may still be open above it (the
    // delete confirmation, which finishes after the account is gone).
    final route = ModalRoute.of(context);
    if (_a.session == null && route != null && route.isActive) {
      Navigator.of(context).removeRoute(route);
    } else {
      setState(() {});
    }
  }

  Future<void> _changePassword() async {
    final done = await showWpSheet<bool>(
      context,
      tall: true,
      builder: (_) => _ChangePasswordSheet(service: _a),
    );
    if (done == true && mounted) {
      // The server removes passkeys with the password they stood beside.
      _message(
        context,
        'Password changed. Other devices are signed out and passkeys are removed.',
      );
    }
  }

  Future<void> _replaceKey() async {
    final offer = await showWpSheet<RecoveryOffer>(
      context,
      tall: true,
      builder: (_) => PasswordSheet(
        title: 'Replace recovery key',
        body: 'A new key is made and the old one stops working once you finish saving it. Enter your password to continue.',
        button: 'Make new key',
        busy: 'Checking',
        onSubmit: _a.newRecoveryKey,
      ),
    );
    if (offer == null || !mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => RecoveryKeyPage(
          deps: widget.deps,
          offer: offer,
          title: 'New recovery key',
          intro: 'This replaces your old key once you finish here. Save it somewhere safe, away from this phone.',
        ),
      ),
    );
  }

  Future<void> _deleteAccount() async {
    // Taken first: signing out ends the account, which closes this page while the sheet is still
    // open, and the confirmation has to be shown after both are gone.
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    // The app's first page outlives this one: the keep-or-delete question is asked from there.
    final root = navigator.context;
    final owner = _a.session?.accountId ?? '';
    final done = await showWpSheet<bool>(
      context,
      tall: true,
      builder: (_) => PasswordSheet(
        title: 'Delete your account?',
        body: 'This deletes your account and every backup on the server. It cannot be undone. Next you choose whether to keep your activities on this phone.',
        button: 'Delete account',
        busy: 'Deleting',
        destructive: true,
        onSubmit: (pw) async {
          await _a.deleteAccount(pw);
          return true;
        },
      ),
    );
    if (done == true) {
      // The profile pictures kept on this phone belong to the deleted account.
      await widget.deps.profile.forgetLocalPhotos(owner);
      widget.deps.profile.clear();
      navigator.popUntil((r) => r.isFirst);
      // Keep them unless the person says otherwise: with the backup gone, this copy is the last.
      if (!root.mounted) return;
      final wipe = await showWpChoiceSheet<bool>(
        root,
        title: 'Your account is deleted. Keep your activities on this phone?',
        options: const [
          (false, 'Keep them on this phone'),
          (true, 'Delete them from this phone too'),
        ],
        selected: false,
      );
      if (wipe == true && root.mounted) {
        final sure = await showWpConfirm(
          root,
          title: 'Delete everything on this phone?',
          message: 'Your account and its backup are gone, so this cannot be undone. Workouts saved to Health Connect stay there. Waypoint closes when it is done.',
          confirm: 'Delete everything',
          destructive: true,
        );
        if (sure && root.mounted) {
          await erasePhoneNow(root, widget.deps);
          return;
        }
      }
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text(
              'Account deleted. Your activities are still on this phone.',
            ),
          ),
        );
    }
  }

  Future<void> _signOut() async {
    final ok = await showWpConfirm(
      context,
      title: 'Sign out?',
      message: 'Your activities stay on this phone. Nothing is deleted.',
      confirm: 'Sign out',
    );
    if (ok) await _a.signOut();
  }

  Future<void> _backup() async {
    final sync = widget.deps.sync;
    if (_a.canSync) {
      await sync.syncNow();
      return;
    }
    final done = await showWpSheet<bool>(
      context,
      tall: true,
      builder: (_) => PasswordSheet(
        title: 'Turn on backup',
        body: 'Backup needs your password once on this phone, to open the key that encrypts your activities.',
        button: 'Turn on backup',
        busy: 'Checking',
        onSubmit: (pw) async {
          await _a.reopenKey(pw);
          return true;
        },
      ),
    );
    if (done == true) await sync.syncNow();
  }

  String _backupValue(SyncService sync) {
    if (!_a.canSync) return 'Off';
    if (sync.running) return 'Syncing';
    if (sync.problem != null) return 'Problem';
    final t = sync.lastSynced;
    return t == null ? 'Not yet' : agoText(t, DateTime.now());
  }

  String? _backupNote(SyncService sync) {
    if (!_a.canSync) return 'Enter your password to turn backup on.';
    if (sync.problem != null) return sync.problem;
    if (sync.skipped > 0) {
      return '${sync.skipped} items could not be backed up.';
    }
    return null;
  }

  String _keyStatus(AccountSession s) {
    if (!s.recoverySet) return 'Not set up';
    return s.confirmationSkipped ? 'Not confirmed' : 'Set up';
  }

  @override
  Widget build(BuildContext context) {
    final s = _a.session;
    if (s == null) return const WpPage(title: 'Account');
    return WpPage(
      title: 'Account',
      children: [
        WpGroup([WpGroupRow('Username', value: s.username)]),
        if (widget.deps.sync.available) ...[
          const WpGroupLabel('Backup'),
          WpGroup([
            WpGroupRow(
              _a.canSync ? 'Back up now' : 'Backup',
              value: _backupValue(widget.deps.sync),
              subtitle: _backupNote(widget.deps.sync),
              onTap: widget.deps.sync.running ? null : _backup,
            ),
          ]),
        ],
        const WpGroupLabel('Security'),
        WpGroup([
          WpGroupRow('Change password', onTap: _changePassword),
          WpGroupRow('Recovery key', value: _keyStatus(s), onTap: _replaceKey),
          if (_passkeys)
            WpGroupRow(
              'Passkeys',
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => PasskeysPage(deps: widget.deps),
                ),
              ),
            ),
          WpGroupRow(
            'Linked devices',
            subtitle: 'Where your account is signed in, and linking another',
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => LinkedDevicesPage(deps: widget.deps),
              ),
            ),
          ),
        ]),
        const SizedBox(height: Sp.xl),
        WpGroup([
          WpGroupRow('Sign out', onTap: _signOut),
          WpGroupRow('Delete account', onTap: _deleteAccount),
        ]),
      ],
    );
  }
}

class _ChangePasswordSheet extends StatefulWidget {
  const _ChangePasswordSheet({required this.service});
  final AccountService service;

  @override
  State<_ChangePasswordSheet> createState() => _ChangePasswordSheetState();
}

class _ChangePasswordSheetState extends State<_ChangePasswordSheet> {
  final _current = TextEditingController();
  final _next = TextEditingController();
  bool _busy = false;
  String? _currentError;
  String? _nextError;
  String? _notice;

  @override
  void dispose() {
    _current.dispose();
    _next.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || _current.text.isEmpty || _next.text.isEmpty) return;
    setState(() => _currentError = _nextError = _notice = null);
    if (_next.text.length < minPasswordLength) {
      return setState(() => _nextError = _strengthWord(1));
    }
    setState(() => _busy = true);
    try {
      await widget.service.changePassword(_current.text, _next.text);
      if (mounted) Navigator.of(context).pop(true);
    } on AccountException catch (e) {
      if (!mounted) return;
      switch (e.problem) {
        case AccountProblem.wrongLogin || AccountProblem.emptyPassword:
          setState(() => _currentError = 'Incorrect password.');
        default:
          setState(() => _notice = e.message);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
    child: SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.l),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Change password',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: Sp.m),
            if (_notice != null) ...[
              NoticeBanner(_notice!),
              const SizedBox(height: Sp.m),
            ],
            _PasswordField(
              controller: _current,
              label: 'Current password',
              error: _currentError,
              enabled: !_busy,
              action: TextInputAction.next,
              onChanged: (_) => setState(() => _currentError = null),
            ),
            const SizedBox(height: Sp.m),
            _PasswordField(
              controller: _next,
              label: 'New password',
              error: _nextError,
              enabled: !_busy,
              newPassword: true,
              onChanged: (_) => setState(() => _nextError = null),
              onSubmitted: (_) => _submit(),
            ),
            const SizedBox(height: Sp.m),
            WpStrengthMeter(
              level: passwordStrength(_next.text),
              label: _strengthWord(passwordStrength(_next.text)),
            ),
            const SizedBox(height: Sp.l),
            WpButton.primary(
              onPressed:
                  _current.text.isNotEmpty && _next.text.isNotEmpty && !_busy
                  ? _submit
                  : null,
              child: _busy
                  ? _working('Changing password')
                  : const Text('Change password'),
            ),
          ],
        ),
      ),
    ),
  );
}

/// A sheet that asks for the password and runs [onSubmit] with it. Used where the master key is
/// needed again (a new recovery key, turning backup on): the password is what opens it.
class PasswordSheet extends StatefulWidget {
  const PasswordSheet({
    super.key,
    required this.title,
    required this.body,
    required this.button,
    required this.busy,
    required this.onSubmit,
    this.destructive = false,
    this.onPasskey,
  });

  /// When set, a "Use a passkey instead" button does the same job with a passkey (ADR 0012).
  final Future<Object?> Function()? onPasskey;
  final String title;
  final String body;
  final String button;
  final String busy;

  /// Shows the main button as a destructive action (red).
  final bool destructive;
  final Future<Object?> Function(String password) onSubmit;

  @override
  State<PasswordSheet> createState() => _PasswordSheetState();
}

class _PasswordSheetState extends State<PasswordSheet> {
  final _password = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  Future<void> _viaPasskey() async {
    final f = widget.onPasskey;
    if (_busy || f == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await f();
      if (mounted) Navigator.of(context).pop(result ?? true);
    } on AccountException catch (e) {
      if (mounted && e.problem != AccountProblem.passkeyCancelled) {
        setState(() => _error = e.message);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _submit() async {
    if (_busy || _password.text.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await widget.onSubmit(_password.text);
      if (mounted) Navigator.of(context).pop(result ?? true);
    } on AccountException catch (e) {
      if (mounted) {
        setState(
          () => _error = e.problem == AccountProblem.wrongLogin
              ? 'Incorrect password.'
              : e.message,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
    child: SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.l),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(widget.title, style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: Sp.s),
            Text(widget.body, style: Theme.of(context).textTheme.bodyMedium),
            const SizedBox(height: Sp.m),
            _PasswordField(
              controller: _password,
              label: 'Password',
              error: _error,
              enabled: !_busy,
              onChanged: (_) => setState(() => _error = null),
              onSubmitted: (_) => _submit(),
            ),
            const SizedBox(height: Sp.l),
            WpButton.primary(
              destructive: widget.destructive,
              onPressed: _password.text.isNotEmpty && !_busy ? _submit : null,
              child: _busy ? _working(widget.busy) : Text(widget.button),
            ),
            if (widget.onPasskey != null) ...[
              const SizedBox(height: Sp.s),
              WpButton.secondaryIcon(
                onPressed: _busy ? null : _viaPasskey,
                icon: const Icon(WpIcons.key),
                label: const Text('Use a passkey instead'),
              ),
            ],
          ],
        ),
      ),
    ),
  );
}
