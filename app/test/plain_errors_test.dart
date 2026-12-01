import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/backend.dart';

/// What the core or Android says when something fails reaches the screen in plain words; the
/// technical text stays in [BackendError.detail] for the code that acts on it and the app log
/// (full review 2026-11-17).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('org.waypoint/native.errors-test');
  late PlatformException next;

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (c) async => throw next,
    );
  });

  Future<BackendError> fail(String code, String? message) async {
    next = PlatformException(code: code, message: message);
    try {
      await NativeBackend(channel).importFile();
    } on BackendError catch (e) {
      return e;
    }
    throw StateError('no error');
  }

  test('a file cut off half way says so plainly', () async {
    final e = await fail('core', 'invalid XML: unexpected end of stream at line 3');
    expect(e.message, isNot(contains('XML')));
    expect(e.message, contains('could not be read'));
    expect(e.detail, startsWith('invalid XML'));
  });

  test('a Java message or a code never reaches the screen, but the code is kept', () async {
    var e = await fail('native', 'Attempt to invoke virtual method on a null object reference');
    expect(e.message, 'Something went wrong. Try again.');
    e = await fail('native', 'IllegalStateException');
    expect(e.message, 'Something went wrong. Try again.');
    e = await fail('core', 'blob_refused');
    expect(e.message, 'Something went wrong. Try again.');
    expect(e.detail, 'blob_refused', reason: 'sync acts on it');
    e = await fail('core', 'internal error');
    expect(e.message, 'Something went wrong. Try again.');
  });

  test('words already written for people stay as they are', () async {
    final e = await fail('core', 'Location access is off for Waypoint');
    expect(e.message, 'Location access is off for Waypoint');
    expect((await fail('core', 'an activity needs a name')).message, 'Give the activity a name.');
    expect((await fail('busy', 'busy')).message, contains('busy with something else'));
    expect((await fail('core', null)).message, 'Something went wrong. Try again.');
  });
}
