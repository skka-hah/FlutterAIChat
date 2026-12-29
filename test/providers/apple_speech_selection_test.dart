import 'dart:async';

import 'package:ai_chat/models/speech/speech_input_config.dart';
import 'package:ai_chat/providers/chat_dependency_providers.dart';
import 'package:ai_chat/providers/speech_recognition_providers.dart';
import 'package:ai_chat/providers/chat_ui_providers.dart';
import 'package:ai_chat/services/audio/audio_capture_service.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/llm_local_defaults.dart';
import 'package:ai_chat/services/speech/aliyun_speech_to_text_service.dart';
import 'package:ai_chat/services/speech/apple_speech_to_text_service.dart';
import 'package:ai_chat/services/speech/cloud_first_speech_to_text_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const cloud = SpeechInputConfig(
    enabled: true,
    provider: 'aliyun',
    apiKey: 'test',
    endpoint: 'wss://speech.example/ws',
    sampleRate: 16000,
    languageHints: ['zh'],
  );
  Future<ProviderContainer> create({
    bool ios = true,
    bool? localOnly,
    AudioCaptureService? recorder,
    SpeechInputConfig? configured = cloud,
    Future<LlmLocalDefaults?> Function()? load,
  }) async {
    SharedPreferences.setMockInitialValues({
      if (localOnly != null) 'speech.useAppleOnDevice': localOnly,
    });
    final prefs = await SharedPreferences.getInstance();
    final repo = AppSettingsRepository(prefs,
        localDefaultsLoader: load ??
            () async => configured == null
                ? null
                : LlmLocalDefaults(speechInput: configured));
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      if (recorder != null)
        audioCaptureServiceProvider.overrideWithValue(recorder),
      appSettingsRepositoryProvider.overrideWithValue(repo),
      appleSpeechSupportedPlatformProvider.overrideWithValue(ios),
    ]);
    addTearDown(container.dispose);
    return container;
  }

  test('iPhone exposes dictation without a cloud endpoint or key', () async {
    final container = await create(configured: null);
    final config = (await container.read(speechInputConfigProvider.future))!;
    expect(config.isValid, isTrue);
    expect(config.provider, 'apple');
    expect(config.apiKey, isEmpty);
    expect(container.read(aliyunRealtimeAsrClientProvider), isNull);
    expect(container.read(speechToTextServiceProvider),
        isA<AppleSpeechToTextService>());
    expect(
        await container.read(aliyunSpeechConfiguredProvider.future), isFalse);
  });

  test('iPhone chooses Aliyun first by default with an offline fallback',
      () async {
    final container = await create();
    expect(await container.read(speechInputConfigProvider.future), same(cloud));
    expect(await container.read(aliyunSpeechConfiguredProvider.future), isTrue);
    expect(container.read(speechToTextServiceProvider),
        isA<CloudFirstSpeechToTextService>());
    expect(container.read(sharedPreferencesProvider).getKeys(), isEmpty);
  });

  test('explicit local-only avoids even loading the cloud configuration',
      () async {
    var reads = 0;
    final container = await create(
        localOnly: true,
        load: () async {
          reads++;
          return const LlmLocalDefaults(speechInput: cloud);
        });
    expect((await container.read(speechInputConfigProvider.future))?.provider,
        'apple');
    expect(container.read(speechToTextServiceProvider),
        isA<AppleSpeechToTextService>());
    expect(reads, 0);
  });

  test('iPhone keeps local recognition if cloud settings cannot be loaded',
      () async {
    final container =
        await create(load: () async => throw StateError('unavailable'));
    expect((await container.read(speechInputConfigProvider.future))?.provider,
        'apple');
    expect(container.read(aliyunRealtimeAsrClientProvider), isNull);
    await expectLater(container.read(aliyunSpeechConfiguredProvider.future),
        throwsStateError);
  });

  for (final invalid in [
    {'enabled': false},
    {'provider': 'other'},
    {'sampleRate': 8000},
    {'endpoint': 'wss://'},
    {'endpoint': 'ws://speech.example'},
    {'apiKey': ''},
  ]) {
    test('unusable cloud setting $invalid keeps Apple available', () async {
      final input = SpeechInputConfig.fromJson({
        'enabled': true,
        'provider': 'aliyun',
        'apiKey': 'test',
        'endpoint': 'wss://speech.example',
        ...invalid,
      });
      final container = await create(configured: input, localOnly: false);
      expect((await container.read(speechInputConfigProvider.future))?.provider,
          'apple');
      expect(container.read(aliyunRealtimeAsrClientProvider), isNull);
      expect(
          await container.read(aliyunSpeechConfiguredProvider.future), isFalse);
    });
  }

  test(
      'changing recognition preference invalidates any pending microphone request',
      () async {
    final recorder = _PermissionGate();
    final container = await create(localOnly: true, recorder: recorder);
    expect((await container.read(speechInputConfigProvider.future))?.provider,
        'apple');
    final selected = container.listen(voiceInputControllerProvider, (_, __) {});
    final oldController = selected.read()!;
    final starting = oldController.pressStart();
    expect(oldController.state.isSessionActive, isTrue);
    expect(container.read(aliyunRealtimeAsrClientProvider), isNull);
    await container
        .read(sharedPreferencesProvider)
        .setBool('speech.useAppleOnDevice', false);
    container.invalidate(useAppleSpeechProvider);
    expect(await container.read(speechInputConfigProvider.future), same(cloud));
    expect(container.read(speechToTextServiceProvider),
        isA<CloudFirstSpeechToTextService>());
    final replacement = selected.read()!;
    expect(replacement, isNot(same(oldController)));
    recorder.permission.complete(true);
    await starting;
    expect(replacement.state.isSessionActive, isFalse);
    await expectLater(oldController.pressStart(), throwsStateError);
    expect(recorder.starts, 0);
  });

  test('non-iOS keeps existing cloud rules', () async {
    final without = await create(ios: false, configured: null);
    expect(await without.read(speechInputConfigProvider.future), isNull);
    final withKey = await create(ios: false);
    expect(await withKey.read(speechInputConfigProvider.future), same(cloud));
    expect(withKey.read(speechToTextServiceProvider),
        isA<AliyunSpeechToTextService>());
  });
}

class _PermissionGate extends Fake implements AudioCaptureService {
  final permission = Completer<bool>();
  int starts = 0;

  @override
  Future<bool> requestPermission() => permission.future;

  @override
  Future<void> start({required int sampleRate}) async => starts++;
}
