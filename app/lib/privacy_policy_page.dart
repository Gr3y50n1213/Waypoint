import 'dart:async';

import 'package:flutter/services.dart' show rootBundle;
import 'package:material_ui/material_ui.dart';

import 'design/wp_layout.dart';
import 'theme.dart';

/// Where the policy's words live: one file for the app and the web page (docs/privacy-policy.md).
const privacyPolicyAsset = 'assets/privacy_policy.md';

/// The terms of use and the health data policy, shared with the website the same way.
const termsAsset = 'assets/terms.md';
const healthDataAsset = 'assets/health_data.md';

/// The website's small inline marks, as plain words: "[label](page.md)" keeps the label and
/// "**bold**" its words.
String plainPolicyText(String s) => s
    .replaceAllMapped(RegExp(r'\[([^\]]+)\]\([^)\s]+\)'), (m) => m[1]!)
    .replaceAllMapped(RegExp(r'\*\*([^*]+)\*\*'), (m) => m[1]!)
    .replaceAllMapped(RegExp(r'`([^`]+)`'), (m) => m[1]!);

/// One piece of the policy: the title, a section heading, a paragraph or a bullet.
enum PolicyKind { title, heading, paragraph, bullet }

typedef PolicyPart = ({PolicyKind kind, String text});

/// The policy's small Markdown ("# " title, "## " headings, "- " bullets, paragraphs) in pieces.
List<PolicyPart> parsePolicy(String source) {
  final out = <PolicyPart>[];
  final para = <String>[];
  void flush() {
    if (para.isEmpty) return;
    out.add((kind: PolicyKind.paragraph, text: plainPolicyText(para.join(' '))));
    para.clear();
  }

  for (final raw in source.split('\n')) {
    final line = raw.trimRight();
    if (line.trim().isEmpty) {
      flush();
    } else if (line.startsWith('## ')) {
      flush();
      out.add((
        kind: PolicyKind.heading,
        text: plainPolicyText(line.substring(3).trim()),
      ));
    } else if (line.startsWith('# ')) {
      flush();
      out.add((kind: PolicyKind.title, text: line.substring(2).trim()));
    } else if (line.startsWith('- ')) {
      flush();
      out.add((
        kind: PolicyKind.bullet,
        text: plainPolicyText(line.substring(2).trim()),
      ));
    } else {
      para.add(line.trim());
    }
  }
  flush();
  return out;
}

/// The privacy policy, in the app. Health Connect opens it at [section] "Health Connect" when it
/// asks what Waypoint does with the data (its permissions rationale), as Health Connect requires.
/// The same page shows the terms ([PrivacyPolicyPage.terms]) and the health data policy
/// ([PrivacyPolicyPage.healthData]).
class PrivacyPolicyPage extends StatefulWidget {
  const PrivacyPolicyPage({
    super.key,
    this.section,
    this.source,
    this.asset = privacyPolicyAsset,
    this.title = 'Privacy policy',
  });

  const PrivacyPolicyPage.terms({super.key, this.source})
    : section = null,
      asset = termsAsset,
      title = 'Terms';

  const PrivacyPolicyPage.healthData({super.key, this.source})
    : section = null,
      asset = healthDataAsset,
      title = 'Health data policy';

  /// Which file to show, and the page's title.
  final String asset;
  final String title;

  /// A heading to show first ("Health Connect").
  final String? section;

  /// The policy text, for tests; read from [privacyPolicyAsset] when null.
  final String? source;

  @override
  State<PrivacyPolicyPage> createState() => _PrivacyPolicyPageState();
}

class _PrivacyPolicyPageState extends State<PrivacyPolicyPage> {
  List<PolicyPart>? _parts;
  final _sectionKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final text =
        widget.source ?? await rootBundle.loadString(widget.asset);
    if (!mounted) return;
    setState(() => _parts = parsePolicy(text));
    if (widget.section != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final c = _sectionKey.currentContext;
        if (c != null && c.mounted) {
          unawaited(Scrollable.ensureVisible(c, alignment: 0.02));
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = context.wp;
    final parts = _parts;
    return WpPage(
      title: widget.title,
      children: [
        // One column, so every heading is built and the page can scroll to [section]; the
        // words can be selected and copied (the contact address).
        if (parts != null)
          SelectionArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final p in parts)
                  switch (p.kind) {
                    // The page bar already says what this is.
                    PolicyKind.title => const SizedBox.shrink(),
                    PolicyKind.heading => Padding(
                      key: p.text == widget.section ? _sectionKey : null,
                      padding: const EdgeInsets.only(top: Sp.l, bottom: Sp.s),
                      child: Semantics(
                        header: true,
                        child: Text(p.text, style: t.textTheme.titleLarge),
                      ),
                    ),
                    PolicyKind.paragraph => Padding(
                      padding: const EdgeInsets.only(bottom: Sp.m),
                      child: Text(p.text, style: t.textTheme.bodyLarge),
                    ),
                    PolicyKind.bullet => Padding(
                      padding: const EdgeInsets.only(bottom: Sp.s),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(top: 9, right: Sp.m),
                            child: Container(
                              width: 6,
                              height: 6,
                              decoration: BoxDecoration(
                                color: c.inkMuted,
                                shape: BoxShape.circle,
                              ),
                            ),
                          ),
                          Expanded(
                            child: Text(p.text, style: t.textTheme.bodyLarge),
                          ),
                        ],
                      ),
                    ),
                  },
              ],
            ),
          ),
      ],
    );
  }
}
