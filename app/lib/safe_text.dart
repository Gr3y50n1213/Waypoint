/// Text someone else wrote (a comment, a message, a post, a name), made safe to show before it
/// reaches the screen. Much of it arrives sealed, so the server cannot clean it; the phone does.
///
/// Removed: control characters, and characters that draw nothing or flip the text's direction
/// (zero-width spaces and joiners, soft hyphens, direction marks and overrides, line and paragraph
/// separators, Hangul fillers, tag characters, the byte order mark), which could make one name
/// pass for another or hide words. With [multiline], line breaks stay (at most two in a row);
/// otherwise they become spaces. At most [max] characters are kept.
///
/// Text is only ever shown as text (never as HTML or a link that runs anything), so this is about
/// what people see, not about code running.
String safeText(String? raw, {int max = 4000, bool multiline = false}) {
  if (raw == null || raw.isEmpty) return '';
  final out = StringBuffer();
  var breaks = 0;
  var count = 0;
  for (final r in raw.runes) {
    if (count >= max) break;
    if (r == 0x0A || r == 0x0D || r == 0x2028 || r == 0x2029) {
      if (!multiline) {
        out.write(' ');
        count++;
        continue;
      }
      if (r == 0x0D) continue;
      if (breaks < 2) {
        out.write('\n');
        count++;
      }
      breaks++;
      continue;
    }
    if (r == 0x09) {
      out.write(' ');
      count++;
      continue;
    }
    if (_hidden(r)) continue;
    breaks = 0;
    out.writeCharCode(r);
    count++;
  }
  return out.toString().trim();
}

bool _hidden(int r) =>
    r < 0x20 ||
    (r >= 0x7F && r <= 0x9F) ||
    r == 0x00AD ||
    r == 0x034F ||
    r == 0x061C ||
    r == 0x115F ||
    r == 0x1160 ||
    r == 0x17B4 ||
    r == 0x17B5 ||
    (r >= 0x180B && r <= 0x180F) ||
    (r >= 0x200B && r <= 0x200F) ||
    (r >= 0x202A && r <= 0x202E) ||
    (r >= 0x2060 && r <= 0x206F) ||
    r == 0x3164 ||
    (r >= 0xFE00 && r <= 0xFE0F) ||
    r == 0xFEFF ||
    r == 0xFFA0 ||
    (r >= 0xFFF9 && r <= 0xFFFB) ||
    (r >= 0xE0000 && r <= 0xE007F) ||
    (r >= 0xE0100 && r <= 0xE01EF);
