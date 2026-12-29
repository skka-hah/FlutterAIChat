import 'package:ai_chat/models/speech/speech_input_config.dart';
import 'package:ai_chat/repositories/llm_local_defaults.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../tool/ios_asr_lab/compare.dart' show benchmarkInput;

void main() {
  const cloud = <String, Object>{
    'enabled': true,
    'provider': 'aliyun',
    'endpoint': 'wss://dashscope.aliyuncs.com/api-ws/v1/inference',
    'apiKey': 'test-only',
    'sampleRate': 16000,
  };

  test('default and explicit local measurements never read defaults', () async {
    Future<LlmLocalDefaults?> unexpected() async => fail('Read defaults');
    for (final input in [
      await benchmarkInput(loadDefaults: null),
      await benchmarkInput(loadDefaults: unexpected),
      await benchmarkInput(loadDefaults: unexpected, localOnly: true),
    ]) {
      expect(input, const SpeechInputConfig.apple());
    }
  });

  test('cloud comparison requires a Debug loader and valid cloud settings',
      () async {
    expect(await benchmarkInput(loadDefaults: null, localOnly: false), isNull);
    expect(
        await benchmarkInput(loadDefaults: () async => null, localOnly: false),
        isNull);
    for (final override in [
      {'enabled': false},
      {'provider': 'apple'},
      {'apiKey': ''},
      {'sampleRate': 8000},
      {'endpoint': 'ws://dashscope.aliyuncs.com'},
      {'endpoint': 'wss://dashscope.aliyuncs.com.invalid'},
    ]) {
      final input = SpeechInputConfig.fromJson({...cloud, ...override});
      expect(
        await benchmarkInput(
          localOnly: false,
          loadDefaults: () async => LlmLocalDefaults(speechInput: input),
        ),
        isNull,
        reason: override.toString(),
      );
    }
  });

  test('explicit comparison uses the injected Debug speech settings', () async {
    final input = SpeechInputConfig.fromJson(cloud);
    expect(
      await benchmarkInput(
        localOnly: false,
        loadDefaults: () async => LlmLocalDefaults(speechInput: input),
      ),
      same(input),
    );
  });
}
