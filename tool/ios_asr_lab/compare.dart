// Opt-in iPhone benchmark entry point. Never opens the microphone or chat store.
// Only the synthetic PCM files described in this tool's README are inputs.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:ai_chat/models/speech/speech_input_config.dart';
import 'package:ai_chat/repositories/llm_local_defaults.dart';
import 'package:ai_chat/services/speech/aliyun_realtime_asr_client.dart';
import 'package:ai_chat/services/speech/aliyun_speech_to_text_service.dart';
import 'package:ai_chat/services/speech/apple_speech_to_text_service.dart';
import 'package:ai_chat/services/speech/speech_to_text_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

/// Measure on-device recognition, optionally comparing the same PCM in Debug.
Future<void> main() async {
  if (!const bool.fromEnvironment('RUN_SYNTHETIC_ASR') || !Platform.isIOS) {
    throw StateError('Opt-in iOS benchmark only');
  }
  WidgetsFlutterBinding.ensureInitialized();
  final progress = ValueNotifier('正在检查中文模型');
  runApp(MaterialApp(
      home: Scaffold(
          body: Center(
              child: ValueListenableBuilder(
                  valueListenable: progress,
                  builder: (_, value, __) => Text(
                      '语音识别对照测试\n\n$value\n\n仅使用合成语音，不打开麦克风',
                      textAlign: TextAlign.center))))));
  final folder =
      Directory('${(await getTemporaryDirectory()).path}/asr-samples');
  final status = File('${folder.parent.path}/asr-status.txt');
  final results = File('${folder.parent.path}/asr-results.jsonl');
  Future<void> update(String text) async {
    progress.value = text;
    await status.writeAsString(text, flush: true);
  }

  try {
    final input = await benchmarkInput(
      loadDefaults:
          kDebugMode ? const AssetLlmLocalDefaultsLoader().load : null,
    );
    if (input == null) {
      return await update(kDebugMode ? '配置无效' : '云端对照仅支持 Debug');
    }
    final localOnly = input.provider == 'apple';
    final list =
        jsonDecode(await File('${folder.path}/manifest.json').readAsString())
            as List;
    await results.writeAsString('');
    await update('检查模型');
    final platform = AppleSpeechPlatform.instance;
    final state = await platform.availability();
    if (state == 'downloadable' || state == 'downloading') {
      await update('正在安装 Apple 中文模型');
      await update('模型状态 ${await platform.prepare()}');
    } else {
      await update('模型状态 $state');
    }
    var index = 0;
    for (var round = 1; round <= 2; round++) {
      for (final sample in list.cast<Map<String, dynamic>>()) {
        final id = sample['id'] as String;
        if (!RegExp(r'^zh\d\d$').hasMatch(id)) throw const FormatException();
        final audio = await File('${folder.path}/$id.pcm').readAsBytes();
        if (audio.length != sample['durationMs'] * 32 ||
            audio.length > 320000) {
          throw const FormatException();
        }
        for (final local
            in localOnly ? const [true] : [round == 1, round != 1]) {
          final name = local ? 'Apple' : 'Aliyun';
          await update(
              '$name $id  ${++index} / ${list.length * (localOnly ? 2 : 4)}');
          final trial = await _trial(input, audio, local);
          await results.writeAsString(
              '${jsonEncode({
                    'id': id,
                    'engine': name,
                    'round': round,
                    ...trial
                  })}\n',
              mode: FileMode.append,
              flush: true);
        }
      }
    }
    await update('完成 $index');
  } catch (error) {
    await update('中断 ${_code(error)}');
  }
}

/// Only an explicit cloud comparison in a build with a Debug loader reads keys.
Future<SpeechInputConfig?> benchmarkInput({
  required Future<LlmLocalDefaults?> Function()? loadDefaults,
  bool localOnly = const bool.fromEnvironment('LOCAL_ONLY', defaultValue: true),
}) async {
  if (localOnly) return const SpeechInputConfig.apple();
  if (loadDefaults == null) return null;
  final input = (await loadDefaults())?.speechInput;
  if (input == null ||
      !input.isValid ||
      input.provider != 'aliyun' ||
      input.sampleRate != 16000) {
    return null;
  }
  final endpoint = Uri.tryParse(input.endpoint);
  if (endpoint == null ||
      endpoint.scheme != 'wss' ||
      endpoint.host != 'dashscope.aliyuncs.com') {
    return null;
  }
  return input;
}

String _code(Object error) =>
    error is PlatformException ? error.code : error.runtimeType.toString();

Future<Map<String, Object?>> _trial(
    SpeechInputConfig config, Uint8List audio, bool local) async {
  final SpeechToTextService service = local
      ? AppleSpeechToTextService()
      : AliyunSpeechToTextService(
          client: DashScopeAliyunRealtimeAsrClient(config: config));
  final clock = Stopwatch();
  int? first;
  int? setup;
  int? finish;
  int? last;
  String? failure;
  final text = StringBuffer();
  void seen(String piece) {
    if (piece.trim().isNotEmpty) first ??= clock.elapsedMilliseconds;
  }

  final listeners = [
    service.partialResults.listen(seen),
    service.finalResults.listen((piece) {
      seen(piece);
      text.write(piece);
    }),
    service.errors.listen((e) => failure ??= _code(e)),
  ];
  try {
    clock.start();
    await service.startSession().timeout(const Duration(seconds: 35));
    setup = clock.elapsedMilliseconds;
    clock.reset();
    const frameSize = 1280;
    for (int offset = 0;
        offset < audio.length && failure == null;
        offset += frameSize) {
      final delay = offset ~/ 32 - clock.elapsedMilliseconds;
      if (delay > 0) await Future<void>.delayed(Duration(milliseconds: delay));
      last = clock.elapsedMilliseconds;
      await service.sendAudioFrame(Uint8List.sublistView(
          audio, offset, min(offset + frameSize, audio.length)));
    }
    await service.finishSession().timeout(const Duration(seconds: 15));
    await Future<void>.delayed(Duration.zero);
    finish = clock.elapsedMilliseconds - (last ?? 0);
  } catch (error) {
    failure ??= _code(error);
  } finally {
    for (final sub in listeners) {
      await sub.cancel();
    }
    await service.close();
  }
  return {
    if (service is AppleSpeechToTextService) 'module': service.engine,
    'setupMs': setup,
    'firstMs': first,
    'finishMs': finish,
    'elapsedAudioMs': last,
    'text': text.toString(),
    'error': failure
  };
}
