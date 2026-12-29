import 'package:ai_chat/services/conversation_file_save.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const channel = MethodChannel('ai_chat/conversation_file_save');
  final bytes = Uint8List.fromList([0, 255, 128, 1]);

  Future<bool> save({String name = '图文介绍.html'}) => saveConversationFile(
        name: name,
        mimeType: 'text/html; charset=utf-8',
        bytes: bytes,
      );

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  test('passes a filename, normalized type and exact bytes to Android',
      () async {
    MethodCall? received;
    messenger.setMockMethodCallHandler(channel, (call) async {
      received = call;
      return true;
    });
    expect(supportsConversationFileSave, isTrue);
    expect(await save(), isTrue);
    expect(received?.method, 'save');
    expect(received?.arguments, {
      'name': '图文介绍.html',
      'mimeType': 'text/html',
      'bytes': bytes,
    });
  });

  test('cancellation is distinct from a failed or missing reply', () async {
    messenger.setMockMethodCallHandler(channel, (_) async => false);
    expect(await save(), isFalse);
    messenger.setMockMethodCallHandler(
        channel, (_) async => throw PlatformException(code: 'write_failed'));
    await expectLater(
        save(),
        throwsA(isA<PlatformException>()
            .having((error) => error.code, 'code', 'write_failed')));
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    await expectLater(save(), throwsStateError);
  });

  test('paths never become filenames and other platforms skip the picker',
      () async {
    var invoked = false;
    messenger.setMockMethodCallHandler(channel, (_) async {
      invoked = true;
      return true;
    });
    for (final name in [' ', '..', 'docs/a.txt', r'docs\a.txt']) {
      await expectLater(save(name: name), throwsArgumentError);
    }
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    expect(supportsConversationFileSave, isFalse);
    await expectLater(save(), throwsUnsupportedError);
    expect(invoked, isFalse);
  });
}
