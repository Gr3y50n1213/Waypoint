import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// The club someone shows beside their name (approved mock-up "Club badge beside a name"): a small
/// tinted chip with the club's initials and name. Read as "Member of …".
class ClubBadgeChip extends StatelessWidget {
  const ClubBadgeChip(this.name, {super.key});
  final String name;

  static String initials(String name) {
    final words = name.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    // The same as the club's own badge (Club.initials).
    if (words.isEmpty) return '?';
    if (words.length == 1) return words.first.characters.take(2).toString().toUpperCase();
    return [for (final w in words.take(2)) w.characters.first.toUpperCase()].join();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    return Semantics(
      label: 'Member of $name',
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.fromLTRB(4, 2, 8, 2),
        decoration: BoxDecoration(
          color: c.primaryContainer,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 16,
              height: 16,
              alignment: Alignment.center,
              decoration: BoxDecoration(color: c.primary, borderRadius: BorderRadius.circular(4)),
              child: Text(
                initials(name),
                style: TextStyle(fontSize: 8, fontWeight: FontWeight.w800, color: c.onPrimary),
              ),
            ),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: c.onPrimaryContainer),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A name with the club shown beside it, when there is one; the name keeps the room it needs and
/// the club's name shortens first.
class NameWithClub extends StatelessWidget {
  const NameWithClub({super.key, required this.name, this.club});
  final Widget name;
  final String? club;

  @override
  Widget build(BuildContext context) {
    final c = club;
    if (c == null || c.isEmpty) return name;
    return Row(
      children: [
        Flexible(flex: 3, child: name),
        const SizedBox(width: 6),
        Flexible(flex: 2, child: ClubBadgeChip(c)),
      ],
    );
  }
}
