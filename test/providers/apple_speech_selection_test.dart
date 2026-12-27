import 'package:ai_chat/models/speech/speech_input_config.dart';
import 'package:ai_chat/providers/chat_dependency_providers.dart';
import 'package:ai_chat/providers/speech_recognition_providers.dart';
import 'package:ai_chat/providers/speech_output_provider.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/llm_local_defaults.dart';
import 'package:ai_chat/services/speech/aliyun_speech_to_text_service.dart';
import 'package:ai_chat/services/speech/apple_speech_to_text_service.dart';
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
  Future<ProviderContainer> create(
      {bool ios = true, bool configured = true}) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final repo = AppSettingsRepository(prefs,
        localDefaultsLoader: () async =>
            configured ? const LlmLocalDefaults(speechInput: cloud) : null);
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      appSettingsRepositoryProvider.overrideWithValue(repo),
      appleSpeechSupportedPlatformProvider.overrideWithValue(ios),
    ]);
    addTearDown(container.dispose);
    return container;
  }

  test('iPhone exposes dictation without a cloud endpoint or key', () async {
    final container = await create(configured: false);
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

  test('cloud credentials never override local and a switch ends voice mode',
      () async {
    final container = await create();
    expect((await container.read(speechInputConfigProvider.future))?.provider,
        'apple');
    final selected =
        container.listen(voiceConversationActiveProvider, (_, __) {});
    container.read(voiceConversationActiveProvider.notifier).state = true;
    expect(container.read(aliyunRealtimeAsrClientProvider), isNull);
    await container
        .read(sharedPreferencesProvider)
        .setBool('speech.useAppleOnDevice', false);
    container.invalidate(useAppleSpeechProvider);
    expect(await container.read(speechInputConfigProvider.future), same(cloud));
    expect(container.read(speechToTextServiceProvider),
        isA<AliyunSpeechToTextService>());
    expect(selected.read(), isFalse);
  });

  test('non-iOS keeps existing cloud rules', () async {
    final without = await create(ios: false, configured: false);
    expect(await without.read(speechInputConfigProvider.future), isNull);
    final withKey = await create(ios: false);
    expect(await withKey.read(speechInputConfigProvider.future), same(cloud));
  });
}
