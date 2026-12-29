import '../models/llm/api_protocol_resolver.dart';
import '../models/llm/llm_config.dart';
import '../models/llm/llm_provider_config.dart';
import '../models/llm/llm_provider_model.dart';
import '../models/session/session_runtime_config.dart';
import '../repositories/app_settings_repository.dart';
import 'model_profile_resolver.dart';

class SessionLlmConfigResolver {
  SessionLlmConfigResolver(this._settingsRepository);

  final AppSettingsRepository _settingsRepository;

  Future<LLMConfig> resolve(
    SessionRuntimeConfig runtimeConfig, {
    SessionRuntimeSlot slot = SessionRuntimeSlot.primary,
  }) async {
    final providers = await _settingsRepository.getProviders();
    final (provider, model) = _modelForSlot(providers, runtimeConfig, slot);
    if (!_settingsRepository.canUseModelForChat(provider, model)) {
      throw StateError('当前模型不适用于对话，请切换模型');
    }
    final apiStyle = const ApiProtocolResolver().resolveStyle(
      provider.baseUrl,
      configuredStyle: provider.apiStyle,
    );

    return LLMConfig(
      apiKey: provider.apiKey,
      apiUrl: provider.baseUrl,
      model: model.id,
      apiStyle: apiStyle,
      modelSettings: model,
      sessionReasoningEffort: slot == SessionRuntimeSlot.primary
          ? runtimeConfig.reasoningEffort
          : null,
      additionalConfig: {
        'llm.selected_provider_id': provider.id,
        'llm.selected_model_id': model.id,
        'llm.selected_api_style': apiStyle.name,
        'llm.selected_base_url': provider.baseUrl,
        'llm.runtime_slot': slot.name,
        'llm.selected_model_supports_image_input':
            ModelProfileResolver.supportsImageInput(model),
        'llm.runtime_selected_model_supports_image_input':
            await _settingsRepository.getRuntimeImageInputSupport(
          providerId: provider.id,
          modelId: model.id,
        ),
      },
    );
  }

  /// An explicitly bound side model can disappear independently of the
  /// primary model. Callers must skip auxiliary requests on a null result.
  Future<LLMConfig?> resolveSideIfAvailable(
      SessionRuntimeConfig runtimeConfig) async {
    try {
      return await resolve(runtimeConfig, slot: SessionRuntimeSlot.side);
    } on StateError {
      return null;
    }
  }

  (LlmProviderConfig, LlmProviderModel) _modelForSlot(
    List<LlmProviderConfig> providers,
    SessionRuntimeConfig runtimeConfig,
    SessionRuntimeSlot slot,
  ) {
    final providerId = runtimeConfig.providerIdForSlot(slot);
    final provider = providers.firstWhere(
      (item) => item.id == providerId,
      orElse: () => throw StateError('provider_not_found:$providerId'),
    );
    final modelId = runtimeConfig.modelIdForSlot(slot);
    final model = provider.models.firstWhere(
      (item) => item.id == modelId,
      orElse: () => throw StateError('model_not_found:$modelId'),
    );
    return (provider, model);
  }
}
