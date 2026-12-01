import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/public_routes.dart';
import 'package:waypoint_app/safe_text.dart';

void main() {
  test('names lose control, invisible and direction-flipping characters', () {
    expect(safeText('An\u{202E}a\u{200B}\u{AD}\u{3164}\u{E0041}'), 'Ana');
    expect(safeText('Sven\u0000\u0007 '), 'Sven');
    expect(safeText('line one\nline two'), 'line one line two');
    expect(safeText('line one\u{2028}line two'), 'line one line two');
  });

  test(
    'a comment keeps its line breaks, at most two in a row, and a length',
    () {
      expect(safeText('one\r\n\n\n\n\ntwo', multiline: true), 'one\n\ntwo');
      expect(safeText('x' * 50, max: 10), 'x' * 10);
      expect(safeText(null), '');
    },
  );

  test('markup is shown as the words typed, never run', () {
    // The app shows text only as text; the characters themselves stay.
    const typed = "<script>alert(1)</script> '; DROP TABLE posts;--";
    expect(safeText(typed), typed);
  });

  test('a shared route with a point off the map is not drawn', () {
    String body(List<List<num>> pts) =>
        base64Encode(utf8.encode(jsonEncode({'v': 1, 'points': pts})));
    expect(
      decodePublicBody(
        body([
          [47.0, 8.0],
          [47.1, 8.1],
        ]),
      ),
      hasLength(2),
    );
    expect(
      decodePublicBody(
        body([
          [47.0, 8.0],
          [147.1, 8.1],
        ]),
      ),
      isNull,
    );
  });
}
