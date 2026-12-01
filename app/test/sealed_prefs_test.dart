import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/backend.dart';

/// Settings that say where you live or about your body, unsent posts and challenge totals are
/// kept sealed in the encrypted database, not in the plain settings file (full review
/// 2026-11-17). The native side is a stand-in: the plain file is [plain], the sealed note
/// [sealed].
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('org.waypoint/native.test');
  late Map<String, String> plain;
  String? sealed;
  late List<String> calls;
  var failSets = 0;
  var slowFirstGet = false;

  setUp(() {
    plain = {};
    sealed = null;
    calls = [];
    failSets = 0;
    slowFirstGet = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (c) async {
      final a = (c.arguments as Map?)?.cast<String, Object?>() ?? const {};
      switch (c.method) {
        case 'prefsGet':
          return jsonEncode(plain);
        case 'prefsSet':
          calls.add('plain:${a['key']}');
          plain[a['key']! as String] = a['value']! as String;
          return null;
        case 'store':
          final args = jsonDecode(a['args']! as String) as Map<String, dynamic>;
          switch (a['method']) {
            case 'store_secret_get':
              final now = sealed;
              if (slowFirstGet) {
                slowFirstGet = false;
                await Future<void>.delayed(const Duration(milliseconds: 50));
              }
              return jsonEncode({'value': now});
            case 'store_secret_set':
              if (failSets > 0) {
                failSets--;
                throw PlatformException(code: 'core', message: 'database is locked');
              }
              calls.add('sealed');
              sealed = args['value'] as String;
              return '{}';
          }
      }
      throw PlatformException(code: 'unknown', message: c.method);
    });
  });

  test('private settings go to the sealed store, never the plain file, and read back as usual', () async {
    final b = NativeBackend(channel);
    await b.prefsSet('privacy.zones', '[{"lat":48.6,"lon":2.02,"r":300}]');
    await b.prefsSet('body.weight', '70.0');
    await b.prefsSet('units', 'metric');
    expect(plain.keys, ['units']);
    expect(sealed, contains('privacy.zones'));
    final got = await b.prefsGet();
    expect(got['privacy.zones'], '[{"lat":48.6,"lon":2.02,"r":300}]');
    expect(got['body.weight'], '70.0');
    expect(got['units'], 'metric');
    // Cleared: gone from the sealed store too.
    await b.prefsSet('body.weight', '');
    expect((await b.prefsGet()).containsKey('body.weight'), isFalse);
  });

  test('a first read that ends late never undoes a write made meanwhile', () async {
    final b = NativeBackend(channel);
    slowFirstGet = true;
    final reading = b.prefsGet();
    await b.prefsSet('body.weight', '70.0');
    await reading;
    await b.prefsSet('body.born', '1990');
    expect(jsonDecode(sealed!), {'body.weight': '70.0', 'body.born': '1990'});
  });

  test('a cleared value does not come back from an old plain copy', () async {
    // An older version left a copy in the plain file next to the sealed one.
    sealed = jsonEncode({'body.weight': '70.0'});
    plain = {'body.weight': '70.0'};
    final b = NativeBackend(channel);
    await b.prefsSet('body.weight', '');
    expect(plain['body.weight'], '');
    final again = NativeBackend(channel);
    expect((await again.prefsGet()).containsKey('body.weight'), isFalse);
  });

  test('values from before are moved out of the plain file once', () async {
    plain = {'privacy.zones': 'Z', 'body.born': '1990', 'posts.pending': 'P', 'units': 'metric'};
    final b = NativeBackend(channel);
    final got = await b.prefsGet();
    expect(got['privacy.zones'], 'Z');
    expect(got['body.born'], '1990');
    expect(plain['privacy.zones'], '', reason: 'blanked in the plain file');
    expect(plain['body.born'], '');
    expect(plain['posts.pending'], '');
    expect(plain['units'], 'metric');
    expect(jsonDecode(sealed!), {'privacy.zones': 'Z', 'body.born': '1990', 'posts.pending': 'P'});
    calls.clear();
    await b.prefsGet();
    expect(calls, isEmpty, reason: 'only once');
  });

  test("a sent post's words and its photos' keys are sealed too, and moved out once (review A9)", () async {
    const x = '{"text":"Ridge with Sam","media":[{"sent":{"id":"m1","key":"PHOTOKEY"}}]}';
    plain = {'extras.act1': x, 'units': 'metric'};
    final b = NativeBackend(channel);
    final got = await b.prefsGet();
    expect(got['extras.act1'], x);
    expect(plain['extras.act1'], '', reason: 'blanked in the plain file');
    expect(jsonDecode(sealed!), {'extras.act1': x});
    await b.prefsSet('extras.act2', x);
    expect(plain.containsKey('extras.act2'), isFalse, reason: 'never written plain');
    expect(NativeBackend.sealedPref('extras.anything'), isTrue);
  });

  test('one failed sealed write does not stop the next, nor show what was not saved (review A4)', () async {
    final b = NativeBackend(channel);
    await b.prefsSet('privacy.ends', '200.0');
    failSets = 1;
    await expectLater(b.prefsSet('privacy.ends', '400.0'), throwsA(isA<BackendError>()));
    expect((await b.prefsGet())['privacy.ends'], '200.0', reason: 'not saved, not shown');
    await b.prefsSet('posts.pending', '[1]');
    expect(jsonDecode(sealed!), {'privacy.ends': '200.0', 'posts.pending': '[1]'}, reason: 'the next write reaches the store');
  });
}
