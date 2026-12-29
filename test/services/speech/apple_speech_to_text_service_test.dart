import 'dart:async';

import 'package:ai_chat/services/speech/apple_speech_to_text_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('ai_chat/apple_speech');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late AppleSpeechPlatform platform;
  late AppleSpeechToTextService service;
  final calls = <MethodCall>[];

  Future<void> event(String method, Map<String, Object?> data) async {
    final bytes =
        const StandardMethodCodec().encodeMethodCall(MethodCall(method, data));
    await messenger.handlePlatformMessage(channel.name, bytes, (_) {});
  }

  setUp(() {
    calls.clear();
    platform = AppleSpeechPlatform(channel);
    service = AppleSpeechToTextService(platform: platform);
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'availability') return 'downloadable';
      if (call.method == 'prepare') return 'ready';
      if (call.method == 'start') return 'speech';
      if (call.method == 'finish') {
        await event('result',
            {'id': (call.arguments as Map)['id'], 'text': '尾句', 'final': true});
      }
      return null;
    });
  });
  tearDown(() async {
    await service.close();
    messenger.setMockMethodCallHandler(channel, null);
    channel.setMethodCallHandler(null);
  });

  test('probing never downloads a model or begins recording', () async {
    expect(await platform.availability(), 'downloadable');
    expect(calls.map((e) => e.method), ['availability']);
    expect(await platform.prepare(), 'ready');
    expect(calls.map((e) => e.method), ['availability', 'prepare']);
  });

  test('frame order, late final, repeated sessions and stale events', () async {
    final partials = <String>[], finals = <String>[];
    service.partialResults.listen(partials.add);
    service.finalResults.listen(finals.add);
    await service.startSession();
    expect(service.engine, 'speech');
    await service.sendAudioFrame(Uint8List.fromList([0, 1, 2, 3]));
    expect((calls.last.arguments as Map)['pcm'], [0, 1, 2, 3]);
    await event('result', {'id': 1, 'text': '你好', 'final': false});
    await event('result', {'id': 1, 'text': '你好。', 'final': true});
    await service.finishSession();
    await service.startSession();
    await event('result', {'id': 1, 'text': '旧会话', 'final': true});
    await event('result', {'id': 2, 'text': '继续', 'final': false});
    await service.close();
    expect(partials, ['你好', '继续']);
    expect(finals, ['你好。', '尾句']);
    expect(calls.map((c) => c.method),
        ['start', 'append', 'finish', 'start', 'cancel']);
  });

  test('an interrupted start releases ownership and ignores stale errors',
      () async {
    final waiting = Completer<String>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'start') return waiting.future;
      return null;
    });
    final pending = service.startSession();
    await service.close();
    final other = AppleSpeechToTextService(platform: platform);
    addTearDown(other.close);
    final errors = <Object>[];
    other.errors.listen(errors.add);
    final next = other.startSession();
    waiting.complete('speech');
    await expectLater(pending, throwsA(isA<PlatformException>()));
    await next;
    await event('failed', {'id': 1, 'code': 'no_speech'});
    await event('failed', {'id': 2, 'code': 'timeout'});
    await Future<void>.delayed(Duration.zero);
    expect((errors.single as PlatformException).code, 'timeout');
    expect(calls.map((c) => c.method), ['start', 'cancel', 'start']);
  });

  test('missing model does not download, start another engine, or send audio',
      () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'start') throw PlatformException(code: 'downloadable');
      return null;
    });
    await expectLater(
        service.startSession(),
        throwsA(isA<PlatformException>()
            .having((e) => e.code, 'code', 'downloadable')));
    await expectLater(service.sendAudioFrame(Uint8List(32)), throwsStateError);
    expect(calls.map((c) => c.method), ['start', 'cancel']);
  });
}
