import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/models/llm/model_capability_source_kind.dart';
import 'package:ai_chat/models/llm/resolved_model_capability.dart';
import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/models/speech/speech_input_config.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/llm_local_defaults.dart';
import 'package:ai_chat/services/image_generation_config_resolver.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FailingSettingsPreferences extends Fake implements SharedPreferences {
  _FailingSettingsPreferences(this.delegate);

  final SharedPreferences delegate;
  String? failNextWrite;
  final List<String> writtenKeys = <String>[];

  @override
  bool? getBool(String key) => delegate.getBool(key);

  @override
  String? getString(String key) => delegate.getString(key);

  @override
  Future<bool> remove(String key) => delegate.remove(key);

  @override
  Future<bool> setString(String key, String value) async {
    writtenKeys.add(key);
    final saved = await delegate.setString(key, value);
    // As with SharedPreferences, the new value is visible to local readers
    // even if the acknowledgment reports a failed write.
    if (key != failNextWrite) return saved;
    failNextWrite = null;
    return false;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('concurrent trust changes preserve both tools', () async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final a = AppSettingsRepository(preferences);
    final b = AppSettingsRepository(preferences);
    await Future.wait(
        [a.addTrustedToolName('Read'), b.addTrustedToolName('Write')]);
    expect(await a.getTrustedToolNames(), {'Read', 'Write'});
  });

  group('image generation selection during catalog changes', () {
    const original = LlmProviderConfig(
      id: 'original-provider',
      name: 'Original',
      apiKey: 'original-key',
      baseUrl: 'https://original.example/v1',
      models: [
        LlmProviderModel(
          id: 'original-image',
          name: 'Original Image',
          supportsImageGeneration: true,
        ),
      ],
    );
    const backupModel = LlmProviderModel(
      id: 'backup-image',
      name: 'Backup Image',
      supportsImageGeneration: true,
    );
    const backup = LlmProviderConfig(
      id: 'backup-provider',
      name: 'Backup',
      apiKey: 'backup-key',
      baseUrl: 'https://backup.example/v1',
      models: [backupModel],
    );
    late AppSettingsRepository repository;
    late _FailingSettingsPreferences preferences;

    Future<ImageGenerationRuntimeConfig?> resolveImageModel() async =>
        const ImageGenerationConfigResolver().resolve(
          providers: await repository.getProviders(),
          additionalConfig: await repository.getAdditionalConfig(),
        );

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      preferences =
          _FailingSettingsPreferences(await SharedPreferences.getInstance());
      repository = AppSettingsRepository(
        preferences,
        localDefaultsLoader: () async => null,
      );
      await repository.saveProvider(original);
    });

    test('keeps the working model when a backup provider is saved', () async {
      expect(await repository.getAdditionalConfig(), isEmpty);
      await repository.saveProvider(backup);
      await (await SharedPreferences.getInstance()).reload();

      final current = await resolveImageModel();
      expect(current?.providerId, original.id);
      expect(current?.model, original.models.single.id);

      await repository.saveImageGenerationSelection(
        providerId: backup.id,
        modelId: backupModel.id,
      );
      expect((await resolveImageModel())?.providerId, backup.id);
      await repository.deleteProvider(backup.id);
      expect(await resolveImageModel(), isNull);
    });

    test('keeps the working model when recommendations append a backup',
        () async {
      expect(await repository.getAdditionalConfig(), isEmpty);
      expect(
        await repository.appendProviderModels(
          providerId: original.id,
          buildAdditions: (_) => [backupModel],
        ),
        isTrue,
      );

      final saved = (await repository.getProviders()).single;
      expect(saved.models.map((model) => model.id),
          [original.models.single.id, backupModel.id]);
      expect((await resolveImageModel())?.model, original.models.single.id);
    });

    test('keeps an invalid explicit selection when new options are saved',
        () async {
      await repository.saveImageGenerationSelection(
        providerId: original.id,
        modelId: 'removed-image',
      );
      await repository.saveProvider(backup);

      expect(
          (await repository
              .getAdditionalConfig())['image_generation.default_model_id'],
          'removed-image');
      expect(await resolveImageModel(), isNull);
    });

    for (final (stage, key) in [
      ('default', 'llm.additional_config_json'),
      ('catalog', 'llm.providers_json'),
    ]) {
      test('a failed $stage write can be retried from the original catalog',
          () async {
        preferences.failNextWrite = key;
        await expectLater(repository.saveProvider(backup), throwsException);

        expect((await repository.getProviders()).map((provider) => provider.id),
            [original.id]);
        expect(await repository.getAdditionalConfig(), isEmpty);
        expect((await resolveImageModel())?.providerId, original.id);

        await repository.saveProvider(backup);
        expect(await repository.getProviders(), hasLength(2));
        expect((await resolveImageModel())?.providerId, original.id);
      });
    }
  });

  group('AppSettingsRepository provider-first settings', () {
    test('stores and retrieves resolved model capability cache entries',
        () async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final repository = AppSettingsRepository(
        preferences,
        localDefaultsLoader: () async => null,
      );

      await repository.saveModelCapabilityCache(
        const ResolvedModelCapability(
          providerId: 'anthropic',
          providerStyle: ApiStyle.anthropicMessages,
          baseUrlFingerprint: 'anthropic::v1',
          modelId: 'claude-sonnet-4-5',
          contextWindowTotal: 200000,
          maxInputTokens: 200000,
          maxOutputTokens: 32000,
          source: ModelCapabilitySourceKind.providerMetadata,
        ),
      );

      final cached = await repository.getModelCapabilityCache(
        providerId: 'anthropic',
        providerStyle: ApiStyle.anthropicMessages,
        baseUrlFingerprint: 'anthropic::v1',
        modelId: 'claude-sonnet-4-5',
      );

      expect(cached?.maxOutputTokens, 32000);
    });

    test('seeds providers from local defaults on first read', () async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final repository = AppSettingsRepository(
        preferences,
        localDefaultsLoader: () async => const LlmLocalDefaults(
          defaultProviderId: 'aigocode',
          defaultModelId: 'gpt-5.4',
          providers: [
            LlmProviderConfig(
              id: 'aigocode',
              name: 'AIGoCode',
              apiKey: 'local-key',
              baseUrl: 'https://api.aigocode.com',
              models: [
                LlmProviderModel(id: 'gpt-5.4', name: 'GPT-5.4'),
              ],
            ),
          ],
        ),
      );

      final providers = await repository.getProviders();
      final selection = await repository.getSelectionState();
      final config = await repository.getLlmConfig();

      expect(providers, hasLength(1));
      expect(providers.single.id, 'aigocode');
      expect(selection.selectedProviderId, 'aigocode');
      expect(selection.selectedModelId, 'gpt-5.4');
      expect(config.apiKey, 'local-key');
      expect(config.apiUrl, 'https://api.aigocode.com');
      expect(config.model, 'gpt-5.4');
      expect(
        config.additionalConfig['llm.selected_base_url'],
        'https://api.aigocode.com',
      );
      expect(
        config.additionalConfig['llm.selected_model_supports_image_input'],
        isTrue,
      );
    });

    test('loads model-level image input capability from provider defaults',
        () async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final repository = AppSettingsRepository(
        preferences,
        localDefaultsLoader: () async => const LlmLocalDefaults(
          defaultProviderId: 'vision',
          defaultModelId: 'vision-model',
          providers: [
            LlmProviderConfig(
              id: 'vision',
              name: 'Vision Provider',
              apiKey: 'local-key',
              baseUrl: 'https://vision.example/v1',
              models: [
                LlmProviderModel(
                  id: 'vision-model',
                  name: 'Vision Model',
                  supportsImageInput: true,
                ),
              ],
            ),
          ],
        ),
      );

      final config = await repository.getLlmConfig();

      expect(
        config.additionalConfig['llm.selected_model_supports_image_input'],
        isTrue,
      );
    });

    test('saved providers and selection override local defaults after seeding',
        () async {
      SharedPreferences.setMockInitialValues({
        'llm.providers_seeded': true,
        'llm.providers_json':
            '[{"id":"saved","name":"Saved","apiKey":"saved-key","baseUrl":"https://saved.example","models":[{"id":"saved-model","name":"Saved Model"}]}]',
        'llm.selection_json':
            '{"selected_provider_id":"saved","selected_model_id":"saved-model","default_provider_id":"saved","default_model_id":"saved-model"}',
      });
      final preferences = await SharedPreferences.getInstance();
      final repository = AppSettingsRepository(
        preferences,
        localDefaultsLoader: () async => const LlmLocalDefaults(
          defaultProviderId: 'local',
          defaultModelId: 'local-model',
          providers: [
            LlmProviderConfig(
              id: 'local',
              name: 'Local',
              apiKey: 'local-key',
              baseUrl: 'https://local.example',
              models: [
                LlmProviderModel(id: 'local-model', name: 'Local Model'),
              ],
            ),
          ],
        ),
      );

      final providers = await repository.getProviders();
      final config = await repository.getLlmConfig();

      expect(providers.single.id, 'saved');
      expect(config.apiKey, 'saved-key');
      expect(config.apiUrl, 'https://saved.example');
      expect(config.model, 'saved-model');
    });

    test('can save provider and update current selection', () async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final repository = AppSettingsRepository(
        preferences,
        localDefaultsLoader: () async => null,
      );

      await repository.saveProvider(
        const LlmProviderConfig(
          id: 'aigocode',
          name: 'AIGoCode',
          apiKey: 'key',
          baseUrl: 'https://api.aigocode.com',
          models: [
            LlmProviderModel(id: 'gpt-5.4', name: 'GPT-5.4'),
            LlmProviderModel(id: 'gpt-5-mini', name: 'GPT-5 Mini'),
          ],
        ),
      );
      await repository.selectProviderAndModel(
        providerId: 'aigocode',
        modelId: 'gpt-5-mini',
      );

      final selection = await repository.getSelectionState();
      final config = await repository.getLlmConfig();

      expect(selection.selectedProviderId, 'aigocode');
      expect(selection.selectedModelId, 'gpt-5-mini');
      expect(config.model, 'gpt-5-mini');
    });

    test('persists user additional config over local defaults', () async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final repository = AppSettingsRepository(
        preferences,
        localDefaultsLoader: () async => const LlmLocalDefaults(
          additionalConfig: {
            'image_generation.quality_default': 'low',
          },
        ),
      );

      await repository.saveImageGenerationSelection(
        providerId: 'beehears',
        modelId: 'gpt-image-2',
      );

      final config = await repository.getAdditionalConfig();
      expect(config['image_generation.default_provider_id'], 'beehears');
      expect(config['image_generation.default_model_id'], 'gpt-image-2');
      expect(config['image_generation.quality_default'], 'low');
    });

    test('allows saving provider before models are discovered', () async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final repository = AppSettingsRepository(
        preferences,
        localDefaultsLoader: () async => null,
      );

      await repository.saveProvider(
        const LlmProviderConfig(
          id: 'openai',
          name: 'OpenAI',
          apiKey: 'key',
          baseUrl: 'https://api.openai.com/v1',
          models: [],
        ),
      );

      final providers = await repository.getProviders();
      final selection = await repository.getSelectionState();

      expect(providers, hasLength(1));
      expect(providers.single.id, 'openai');
      expect(providers.single.models, isEmpty);
      expect(selection.selectedProviderId, 'openai');
      expect(selection.selectedModelId, isNull);
    });

    test('falls back to first provider model when selected model disappears',
        () async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final repository = AppSettingsRepository(
        preferences,
        localDefaultsLoader: () async => null,
      );

      await repository.saveProvider(
        const LlmProviderConfig(
          id: 'aigocode',
          name: 'AIGoCode',
          apiKey: 'key',
          baseUrl: 'https://api.aigocode.com',
          models: [
            LlmProviderModel(id: 'gpt-5.4', name: 'GPT-5.4'),
            LlmProviderModel(id: 'gpt-5-mini', name: 'GPT-5 Mini'),
          ],
        ),
      );
      await repository.selectProviderAndModel(
        providerId: 'aigocode',
        modelId: 'gpt-5-mini',
      );

      await repository.saveProvider(
        const LlmProviderConfig(
          id: 'aigocode',
          name: 'AIGoCode',
          apiKey: 'key',
          baseUrl: 'https://api.aigocode.com',
          models: [
            LlmProviderModel(id: 'gpt-5.4', name: 'GPT-5.4'),
          ],
        ),
      );

      final selection = await repository.getSelectionState();
      final config = await repository.getLlmConfig();

      expect(selection.selectedModelId, 'gpt-5.4');
      expect(config.model, 'gpt-5.4');
    });

    test('loads tavily web search config from local defaults', () async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final repository = AppSettingsRepository(
        preferences,
        localDefaultsLoader: () async => const LlmLocalDefaults(
          defaultProviderId: 'aigocode',
          defaultModelId: 'gpt-5.4',
          providers: [
            LlmProviderConfig(
              id: 'aigocode',
              name: 'AIGoCode',
              apiKey: 'local-key',
              baseUrl: 'https://local.example/v1',
              models: [
                LlmProviderModel(id: 'gpt-5.4', name: 'GPT-5.4'),
              ],
            ),
          ],
          additionalConfig: {
            'web_search.provider': 'tavily',
            'web_search.tavily_api_key': 'tavily-local-key',
            'web_search.tavily_base_url': 'https://api.tavily.com/search',
          },
        ),
      );

      final config = await repository.getLlmConfig();

      expect(config.additionalConfig['web_search.provider'], 'tavily');
      expect(
        config.additionalConfig['web_search.tavily_api_key'],
        'tavily-local-key',
      );
      expect(
        config.additionalConfig['web_search.tavily_base_url'],
        'https://api.tavily.com/search',
      );
    });

    test('loads speech input config from local defaults', () async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final repository = AppSettingsRepository(
        preferences,
        localDefaultsLoader: () async => const LlmLocalDefaults(
          defaultProviderId: 'aigocode',
          defaultModelId: 'gpt-5.4',
          providers: [
            LlmProviderConfig(
              id: 'aigocode',
              name: 'AIGoCode',
              apiKey: 'local-key',
              baseUrl: 'https://local.example/v1',
              models: [
                LlmProviderModel(id: 'gpt-5.4', name: 'GPT-5.4'),
              ],
            ),
          ],
          speechInput: SpeechInputConfig(
            enabled: true,
            provider: 'aliyun',
            endpoint: 'wss://speech.example/ws',
            apiKey: 'speech-key',
            sampleRate: 16000,
            languageHints: ['zh', 'en'],
          ),
        ),
      );

      final config = await repository.getSpeechInputConfig();

      expect(config, isNotNull);
      expect(config!.enabled, isTrue);
      expect(config.provider, 'aliyun');
      expect(config.endpoint, 'wss://speech.example/ws');
      expect(config.apiKey, 'speech-key');
      expect(config.sampleRate, 16000);
      expect(config.languageHints, const ['zh', 'en']);
    });

    test('runtime image capability override is returned when present',
        () async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final repository = AppSettingsRepository(
        preferences,
        localDefaultsLoader: () async => const LlmLocalDefaults(
          defaultProviderId: 'beehears-responses',
          defaultModelId: 'gpt-5.4',
          providers: [
            LlmProviderConfig(
              id: 'beehears-responses',
              name: 'BeeHears Responses',
              apiKey: 'local-key',
              baseUrl: 'https://ai.beehears.com/v1',
              models: [
                LlmProviderModel(
                  id: 'gpt-5.4',
                  name: 'GPT-5.4',
                  supportsImageInput: false,
                ),
              ],
            ),
          ],
        ),
      );

      await repository.saveRuntimeImageInputSupport(
        providerId: 'beehears-responses',
        modelId: 'gpt-5.4',
        supportsImageInput: true,
      );

      expect(
        await repository.getRuntimeImageInputSupport(
          providerId: 'beehears-responses',
          modelId: 'gpt-5.4',
        ),
        isTrue,
      );
    });

    test('returns null when speech input config is absent', () async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final repository = AppSettingsRepository(
        preferences,
        localDefaultsLoader: () async => const LlmLocalDefaults(
          defaultProviderId: 'aigocode',
          defaultModelId: 'gpt-5.4',
          providers: [
            LlmProviderConfig(
              id: 'aigocode',
              name: 'AIGoCode',
              apiKey: 'local-key',
              baseUrl: 'https://local.example/v1',
              models: [
                LlmProviderModel(id: 'gpt-5.4', name: 'GPT-5.4'),
              ],
            ),
          ],
        ),
      );

      final config = await repository.getSpeechInputConfig();

      expect(config, isNull);
    });

    test(
        'serializes concurrent runtime image support and model capability cache writes',
        () async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final repoA = AppSettingsRepository(
        preferences,
        localDefaultsLoader: () async => null,
      );
      final repoB = AppSettingsRepository(
        preferences,
        localDefaultsLoader: () async => null,
      );

      await Future.wait([
        repoA.saveRuntimeImageInputSupport(
          providerId: 'p1',
          modelId: 'm1',
          supportsImageInput: true,
        ),
        repoB.saveRuntimeImageInputSupport(
          providerId: 'p2',
          modelId: 'm2',
          supportsImageInput: false,
        ),
        repoA.saveModelCapabilityCache(
          const ResolvedModelCapability(
            providerId: 'p1',
            providerStyle: ApiStyle.responses,
            baseUrlFingerprint: 'fp1',
            modelId: 'm1',
            contextWindowTotal: 128000,
            maxInputTokens: 128000,
            maxOutputTokens: 16000,
            source: ModelCapabilitySourceKind.providerMetadata,
          ),
        ),
        repoB.saveModelCapabilityCache(
          const ResolvedModelCapability(
            providerId: 'p2',
            providerStyle: ApiStyle.anthropicMessages,
            baseUrlFingerprint: 'fp2',
            modelId: 'm2',
            contextWindowTotal: 200000,
            maxInputTokens: 200000,
            maxOutputTokens: 32000,
            source: ModelCapabilitySourceKind.providerMetadata,
          ),
        ),
      ]);

      expect(
        await repoA.getRuntimeImageInputSupport(
          providerId: 'p1',
          modelId: 'm1',
        ),
        isTrue,
      );
      expect(
        await repoA.getRuntimeImageInputSupport(
          providerId: 'p2',
          modelId: 'm2',
        ),
        isFalse,
      );
      expect(
        (await repoA.getModelCapabilityCache(
          providerId: 'p1',
          providerStyle: ApiStyle.responses,
          baseUrlFingerprint: 'fp1',
          modelId: 'm1',
        ))
            ?.maxOutputTokens,
        16000,
      );
      expect(
        (await repoA.getModelCapabilityCache(
          providerId: 'p2',
          providerStyle: ApiStyle.anthropicMessages,
          baseUrlFingerprint: 'fp2',
          modelId: 'm2',
        ))
            ?.maxOutputTokens,
        32000,
      );
    });

    test('getSelectionState skips redundant preference write when unchanged',
        () async {
      SharedPreferences.setMockInitialValues({
        'llm.providers_seeded': true,
        'llm.providers_json':
            '[{"id":"saved","name":"Saved","apiKey":"k","baseUrl":"https://saved.example/v1","models":[{"id":"m1","name":"M1"}]}]',
        'llm.selection_json':
            '{"selected_provider_id":"saved","selected_model_id":"m1"}',
      });
      final tracking =
          _FailingSettingsPreferences(await SharedPreferences.getInstance());
      final repository = AppSettingsRepository(
        tracking,
        localDefaultsLoader: () async => null,
      );

      final selection = await repository.getSelectionState();
      expect(selection.selectedProviderId, 'saved');
      expect(selection.selectedModelId, 'm1');
      expect(tracking.writtenKeys, isNot(contains('llm.selection_json')));
    });
  });
}
