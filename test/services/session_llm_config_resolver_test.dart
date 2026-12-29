import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/models/llm/model_capability_override.dart';
import 'package:ai_chat/models/llm/model_capability_source_kind.dart';
import 'package:ai_chat/models/llm/model_features.dart';
import 'package:ai_chat/models/session/session_runtime_config.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/llm_local_defaults.dart';
import 'package:ai_chat/services/image_generation_config_resolver.dart';
import 'package:ai_chat/services/model_budget_registry.dart';
import 'package:ai_chat/services/model_capability_resolver.dart';
import 'package:ai_chat/services/session_llm_config_resolver.dart';
import 'package:ai_chat/services/session_runtime_config_service.dart';
import 'package:ai_chat/services/session_token_budget_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('dedicated image defaults and side slots resolve only to chat models',
      () async {
    const imageId = 'google/gemini-nano-banana-3';
    const chatId = 'multimodal-chat';
    const imageProvider = LlmProviderConfig(
      id: 'images',
      name: 'Images',
      apiKey: 'image-fixture-key',
      baseUrl: 'https://image.example/v1/chat/completions',
      models: [
        LlmProviderModel(
          id: imageId,
          name: 'Nano Banana 3',
          supportsImageGeneration: true,
          discoveredMetadata: ModelCapabilityOverride(
            features: ModelFeatures(outputModalities: ['text', 'image']),
          ),
        ),
      ],
    );
    const chatProvider = LlmProviderConfig(
      id: 'chat',
      name: 'Chat',
      apiKey: 'chat-fixture-key',
      baseUrl: 'https://chat.example/v1/chat/completions',
      models: [
        LlmProviderModel(
            id: 'custom-renderer',
            name: 'Custom renderer',
            supportsImageGeneration: true),
        LlmProviderModel(
          id: chatId,
          name: 'General multimodal chat',
          supportsImageGeneration: true,
          discoveredMetadata: ModelCapabilityOverride(
            features: ModelFeatures(
              inputModalities: ['text', 'image'],
              outputModalities: ['text', 'image'],
            ),
          ),
        ),
      ],
      sideModelId: 'custom-renderer',
    );
    SharedPreferences.setMockInitialValues({});
    final settings = AppSettingsRepository(
      await SharedPreferences.getInstance(),
      localDefaultsLoader: () async => const LlmLocalDefaults(
        defaultProviderId: 'images',
        defaultModelId: imageId,
        providers: [imageProvider, chatProvider],
      ),
    );

    final selection = await settings.getSelectionState();
    expect(selection.selectedProviderId, 'chat');
    expect(selection.selectedModelId, chatId);
    expect((await settings.getLlmConfig()).model, chatId);
    await expectLater(
        settings.selectProviderAndModel(
          providerId: 'images',
          modelId: imageId,
        ),
        throwsStateError);

    final service = SessionRuntimeConfigService(
      settingsRepository: settings,
      runtimeConfigRepository: null,
    );
    final draft = await service.createDraftRuntime();
    expect(draft.modelId, chatId);
    expect(draft.sideModelId, isNull);
    await expectLater(
        service.updateRuntime(
          groupId: SessionRuntimeConfigService.draftGroupId,
          providerId: 'images',
          modelId: imageId,
        ),
        throwsStateError);
    final resolver = SessionLlmConfigResolver(settings);
    final old = draft.copyWith(
        sideProviderId: 'images',
        sideModelId: imageId,
        reasoningEffort: 'high');
    final side = await resolver.resolve(old, slot: SessionRuntimeSlot.side);
    expect(side.model, chatId);
    expect(side.sessionReasoningEffort, isNull);
    expect(side.additionalConfig['llm.runtime_slot'], 'side');
    expect(
        side.additionalConfig['llm.selected_model_supports_image_input'], true);
    await expectLater(
        resolver.resolve(old.copyWith(providerId: 'images', modelId: imageId)),
        throwsStateError);

    final inventory = await settings.getProviders();
    expect(inventory.first.models.single.id, imageId);
    expect(inventory.last.sideModelId, 'custom-renderer');
    await settings.saveImageGenerationSelection(
        providerId: 'images', modelId: imageId);
    final image = const ImageGenerationConfigResolver().resolve(
      providers: inventory,
      additionalConfig: await settings.getAdditionalConfig(),
    );
    expect(image?.model, imageId);
  });

  test('builds LLMConfig from a session runtime config and provider catalog',
      () async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final repository = AppSettingsRepository(
      preferences,
      localDefaultsLoader: () async => const LlmLocalDefaults(
        defaultProviderId: 'openai',
        defaultModelId: 'gpt-5.4',
        providers: [
          LlmProviderConfig(
            id: 'anthropic',
            name: 'Anthropic',
            apiKey: 'anthropic-key',
            // This gateway URL has no endpoint suffix to identify the protocol.
            baseUrl: 'https://gateway.example/v1',
            apiStyle: ApiStyle.anthropicMessages,
            models: [
              LlmProviderModel(
                id: 'claude-sonnet-4-5',
                name: 'Claude Sonnet 4.5',
              ),
            ],
          ),
        ],
      ),
    );
    final resolver = SessionLlmConfigResolver(repository);

    final config = await resolver.resolve(
      SessionRuntimeConfig(
        groupId: 42,
        providerId: 'anthropic',
        modelId: 'claude-sonnet-4-5',
        providerStyle: ChatTurnProviderStyle.anthropicMessages,
        reasoningEffort: 'high',
      ),
    );

    expect(config.apiKey, 'anthropic-key');
    expect(config.apiUrl, 'https://gateway.example/v1');
    expect(config.model, 'claude-sonnet-4-5');
    expect(config.sessionReasoningEffort, 'high');
    expect(config.apiStyle, ApiStyle.anthropicMessages);
    expect(config.additionalConfig['llm.selected_api_style'],
        ApiStyle.anthropicMessages.name);
    expect(config.additionalConfig['llm.selected_provider_id'], 'anthropic');
    expect(
      config.additionalConfig['llm.selected_model_id'],
      'claude-sonnet-4-5',
    );
  });

  test('resolves side slot config when session runtime provides one', () async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final repository = AppSettingsRepository(
      preferences,
      localDefaultsLoader: () async => const LlmLocalDefaults(
        defaultProviderId: 'primary-provider',
        defaultModelId: 'primary-model',
        providers: [
          LlmProviderConfig(
            id: 'primary-provider',
            name: 'Primary',
            apiKey: 'primary-key',
            baseUrl: 'https://primary.example/v1/chat/completions',
            apiStyle: ApiStyle.chatCompletions,
            models: [
              LlmProviderModel(id: 'primary-model', name: 'Primary Model'),
            ],
          ),
          LlmProviderConfig(
            id: 'side-provider',
            name: 'Side',
            apiKey: 'side-key',
            baseUrl: 'https://side.example/v1/messages',
            apiStyle: ApiStyle.anthropicMessages,
            models: [
              LlmProviderModel(id: 'side-model', name: 'Side Model'),
            ],
          ),
        ],
      ),
    );
    final resolver = SessionLlmConfigResolver(repository);

    final config = await resolver.resolve(
      SessionRuntimeConfig(
        groupId: 7,
        providerId: 'primary-provider',
        modelId: 'primary-model',
        providerStyle: ChatTurnProviderStyle.openaiChatCompletions,
        sideProviderId: 'side-provider',
        sideModelId: 'side-model',
        sideProviderStyle: ChatTurnProviderStyle.anthropicMessages,
      ),
      slot: SessionRuntimeSlot.side,
    );

    expect(config.apiKey, 'side-key');
    expect(config.apiUrl, 'https://side.example/v1/messages');
    expect(config.model, 'side-model');
    expect(config.apiStyle, ApiStyle.anthropicMessages);
  });

  test('side slot falls back to primary config when side binding is unset',
      () async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final repository = AppSettingsRepository(
      preferences,
      localDefaultsLoader: () async => const LlmLocalDefaults(
        defaultProviderId: 'primary-provider',
        defaultModelId: 'primary-model',
        providers: [
          LlmProviderConfig(
            id: 'primary-provider',
            name: 'Primary',
            apiKey: 'primary-key',
            baseUrl: 'https://primary.example/v1',
            apiStyle: ApiStyle.responses,
            models: [
              LlmProviderModel(id: 'primary-model', name: 'Primary Model'),
            ],
          ),
        ],
      ),
    );
    final resolver = SessionLlmConfigResolver(repository);

    final config = await resolver.resolve(
      SessionRuntimeConfig(
        groupId: 9,
        providerId: 'primary-provider',
        modelId: 'primary-model',
        providerStyle: ChatTurnProviderStyle.openaiResponses,
      ),
      slot: SessionRuntimeSlot.side,
    );

    expect(config.apiKey, 'primary-key');
    expect(config.apiUrl, 'https://primary.example/v1');
    expect(config.model, 'primary-model');
    expect(config.apiStyle, ApiStyle.responses);
  });

  test('Luna resolves the same total context in the primary and side slots',
      () async {
    SharedPreferences.setMockInitialValues({});
    final repository = AppSettingsRepository(
      await SharedPreferences.getInstance(),
      localDefaultsLoader: () async => const LlmLocalDefaults(
        defaultProviderId: 'openai',
        defaultModelId: 'gpt-6-luna',
        providers: [
          LlmProviderConfig(
            id: 'openai',
            name: 'OpenAI',
            apiKey: 'test-key',
            baseUrl: 'https://gateway.example/v1',
            apiStyle: ApiStyle.responses,
            models: [LlmProviderModel(id: 'gpt-6-luna', name: 'GPT-6 Luna')],
          ),
        ],
      ),
    );
    final configResolver = SessionLlmConfigResolver(repository);
    final budgetService = SessionTokenBudgetService(
      modelCapabilityResolver: ModelCapabilityResolver(
        settingsRepository: repository,
        budgetRegistry: ModelBudgetRegistry(),
      ),
    );
    final session = SessionRuntimeConfig(
      groupId: 42,
      providerId: 'openai',
      modelId: 'gpt-6-luna',
      providerStyle: ChatTurnProviderStyle.openaiResponses,
      sideProviderId: 'openai',
      sideModelId: 'gpt-6-luna',
      sideProviderStyle: ChatTurnProviderStyle.openaiResponses,
      reasoningEffort: 'high',
    );

    for (final slot in SessionRuntimeSlot.values) {
      final config = await configResolver.resolve(session, slot: slot);
      expect(config.additionalConfig['llm.runtime_slot'], slot.name);
      final cached = budgetService.resolveCachedBudgetForRuntime(config);
      final runtime = await budgetService.resolveBudgetForRuntime(config);

      for (final budget in [cached, runtime]) {
        expect(
            budget.capability.source, ModelCapabilitySourceKind.builtinCatalog);
        expect(budget.capability.contextWindowTotal, 1050000);
        expect(budget.maxContextTokens, 1050000);
        expect(budget.capability.maxOutputTokens, 128000);
        expect(budget.capability.maxInputTokens, 922000);
        expect(budget.effectiveInputBudget, 922000);
      }
    }
  });
}
