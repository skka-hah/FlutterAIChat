import 'dart:async';

import 'package:ai_chat/services/speech/speech_output.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tts/flutter_tts.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Tts plugin;
  late PlatformSpeechEngine engine;
  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    plugin = _Tts();
    engine = PlatformSpeechEngine(engine: plugin);
  });
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('iOS reclaims playback after recording and releases it on completion',
      () async {
    await engine.speak('回答');
    await engine.speak('下一次');
    expect(plugin.calls, [
      for (final text in ['回答', '下一次']) ...[
        'await',
        'playback',
        'activate',
        text,
        'release'
      ],
    ]);
  });

  test('iOS never reports a failed setup as a completed answer', () async {
    plugin.canConfigure = false;
    await expectLater(engine.speak('回答'), throwsStateError);
    expect(plugin.calls, ['await', 'playback']);
    plugin.canConfigure = true;
    plugin.canActivate = false;
    await expectLater(engine.speak('回答'), throwsStateError);
    expect(plugin.calls, endsWithCalls(['activate', 'release']));
    expect(plugin.calls, isNot(contains('回答')));
  });

  test('stop while activating cannot start late or steal the next session',
      () async {
    final activation = plugin.activation = Completer<int>();
    final pending = engine.speak('已停止');
    await Future<void>.delayed(Duration.zero);
    await engine.stop();
    activation.complete(1);
    await pending;
    expect(plugin.calls, ['await', 'playback', 'activate', 'stop', 'release']);
    await engine.speak('新回答');
    expect(plugin.calls, endsWithCalls(['activate', '新回答', 'release']));
  });

  test('system cancellation ends iOS playback even without a speak result',
      () async {
    plugin.playback = Completer<int>();
    final pending = engine.speak('中断');
    await Future<void>.delayed(Duration.zero);
    plugin.onCancel!();
    await expectLater(pending, throwsStateError);
    expect(plugin.calls.last, 'release');
  });

  test('stopping a reading releases the session before dictation can start',
      () async {
    final output = SpeechOutput(engine);
    addTearDown(output.dispose);
    plugin.playback = Completer<int>();
    final result = output.play(Object(), '第一段');
    await Future<void>.delayed(Duration.zero);
    await output.stop();
    expect(await result, isFalse);
    expect(plugin.calls, endsWithCalls(['第一段', 'stop', 'release']));
    plugin.playback = null;
    expect(await output.play(Object(), '另一段'), isTrue);
  });

  test('other platforms use their existing playback API', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await engine.speak('test');
    await engine.stop();
    expect(plugin.calls, ['await', 'test', 'stop']);
  });
}

Matcher endsWithCalls(List<String> expected) => predicate<List<String>>(
    (calls) => listEquals(calls.reversed.take(expected.length).toList(),
        expected.reversed.toList()),
    'ends with $expected');

class _Tts extends Fake implements FlutterTts {
  final calls = <String>[];
  bool canConfigure = true;
  bool canActivate = true;
  Completer<int>? activation;
  Completer<int>? playback;
  VoidCallback? onStart;
  VoidCallback? onCancel;

  @override
  Future<int> awaitSpeakCompletion(bool awaitCompletion) async {
    expect(awaitCompletion, isTrue);
    calls.add('await');
    return 1;
  }

  @override
  Future<int> setIosAudioCategory(IosTextToSpeechAudioCategory category,
      List<IosTextToSpeechAudioCategoryOptions> options,
      [IosTextToSpeechAudioMode mode =
          IosTextToSpeechAudioMode.defaultMode]) async {
    expect(category, IosTextToSpeechAudioCategory.playback);
    expect(mode, IosTextToSpeechAudioMode.spokenAudio);
    calls.add('playback');
    return canConfigure ? 1 : 0;
  }

  @override
  Future<int> setSharedInstance(bool sharedSession) async {
    calls.add(sharedSession ? 'activate' : 'release');
    if (!sharedSession) return 1;
    if (activation != null) return activation!.future;
    return canActivate ? 1 : 0;
  }

  @override
  void setStartHandler(VoidCallback callback) => onStart = callback;

  @override
  void setCancelHandler(VoidCallback callback) => onCancel = callback;

  @override
  Future<int> speak(String text, {bool focus = false}) async {
    calls.add(text);
    onStart?.call();
    return playback?.future ?? Future.value(1);
  }

  @override
  Future<int> stop() async {
    calls.add('stop');
    onCancel?.call();
    return 1;
  }
}
