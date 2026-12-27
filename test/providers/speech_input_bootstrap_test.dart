import 'package:ai_chat/bootstrap/app_bootstrap_state.dart';
import 'package:ai_chat/bootstrap/app_runtime.dart';
import 'package:ai_chat/models/speech/speech_input_config.dart';
import 'package:ai_chat/providers/chat_dependency_providers.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/llm_local_defaults.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('speech configuration follows the first frame through runtime startup',
      () async {
    const input = SpeechInputConfig(
      enabled: true,
      provider: 'aliyun',
      endpoint: 'wss://speech.example/ws',
      apiKey: 'test',
      sampleRate: 16000,
      languageHints: ['zh'],
    );
    SharedPreferences.setMockInitialValues({});
    final runtime = _SpeechRuntime(AppSettingsRepository(
      await SharedPreferences.getInstance(),
      localDefaultsLoader: () async =>
          const LlmLocalDefaults(speechInput: input),
    ));
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final bootstrap =
        container.read(appBootstrapStateNotifierProvider.notifier);
    bootstrap.update(const AppBootstrapState<Object?>.booting());

    // The composer subscribes before the settings repository is available.
    final config = container.listen(speechInputConfigProvider, (_, __) {});
    await container.pump();
    expect(config.read(), const AsyncData<SpeechInputConfig?>(null));

    bootstrap.update(AppBootstrapState<Object?>.ready(runtime));
    await container.pump();
    expect(await container.read(speechInputConfigProvider.future), same(input));
    expect(config.read().valueOrNull, same(input));
  });
}

class _SpeechRuntime extends Fake implements AppRuntime {
  _SpeechRuntime(this.appSettingsRepository);

  @override
  final AppSettingsRepository appSettingsRepository;
}
