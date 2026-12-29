import '../models/llm/api_protocol_resolver.dart';
import '../models/llm/llm_provider_config.dart';
import '../models/llm/llm_provider_model.dart';
import '../models/llm/model_features.dart';
import '../models/llm/model_capability_source_kind.dart';
import '../models/session/session_runtime_config.dart';
import '../repositories/app_settings_repository.dart';
import '../repositories/session_runtime_config_repository.dart';
import 'model_profile_resolver.dart';

class SessionRuntimeConfigService {
  static const int draftGroupId = -1;

  SessionRuntimeConfigService({
    required AppSettingsRepository? settingsRepository,
    required SessionRuntimeConfigRepository? runtimeConfigRepository,
  })  : _settingsRepository = settingsRepository,
        _runtimeConfigRepository = runtimeConfigRepository;

  final AppSettingsRepository? _settingsRepository;
  final SessionRuntimeConfigRepository? _runtimeConfigRepository;

  /// Callers about to execute a turn require a configured model.
  Future<SessionRuntimeConfig> createDraftRuntime({
    SessionRuntimeConfig? currentRuntime,
  }) async {
    return await createDraftRuntimeIfConfigured(
            currentRuntime: currentRuntime) ??
        (throw StateError('请先在设置中配置提供方和模型'));
  }

  /// A fresh installation can open an editable draft before choosing a model.
  Future<SessionRuntimeConfig?> createDraftRuntimeIfConfigured({
    SessionRuntimeConfig? currentRuntime,
  }) async {
    final settingsRepository = _settingsRepository;
    if (settingsRepository == null) {
      throw StateError('app_settings_repository_unavailable');
    }
    final providers = await settingsRepository.getProviders();
    if (providers.isEmpty) return null;
    final inherited = _resolveRuntimeIfValid(
      providers: providers,
      runtime: currentRuntime,
    );
    final selection = await settingsRepository.getSelectionState();
    final selected = _resolveSelectedRuntime(
      providers: providers,
      selectedProviderId: selection.selectedProviderId,
      selectedModelId: selection.selectedModelId,
    );
    final resolved =
        inherited ?? selected ?? _resolveFirstAvailableRuntime(providers);
    if (resolved == null) return null;
    final provider = resolved.$1;
    final model = resolved.$2;
    final sideModel = _resolveExplicitSideModel(provider);
    final apiStyle = provider.apiStyle ??
        const ApiProtocolResolver().resolveStyle(provider.baseUrl);
    return SessionRuntimeConfig(
      groupId: draftGroupId,
      providerId: provider.id,
      modelId: model.id,
      providerStyle: apiStyle.toChatTurnProviderStyle(),
      sideProviderId: sideModel == null ? null : provider.id,
      sideModelId: sideModel?.id,
      sideProviderStyle:
          sideModel == null ? null : apiStyle.toChatTurnProviderStyle(),
    );
  }

  Future<SessionRuntimeConfig?> loadPersisted(int groupId) async {
    return _runtimeConfigRepository?.getByGroup(groupId);
  }

  /// Updates a selection or changes reasoning effort on the same model.
  /// [inheritModelEffort] removes the session override.
  Future<SessionRuntimeConfig> updateRuntime({
    required int groupId,
    required String providerId,
    required String modelId,
    String? reasoningEffort,
    bool inheritModelEffort = false,
    SessionRuntimeConfig? currentRuntime,
  }) async {
    final settingsRepository = _settingsRepository;
    if (settingsRepository == null) {
      throw StateError('app_settings_repository_unavailable');
    }

    final providers = await settingsRepository.getProviders();
    final provider = providers.firstWhere(
      (item) => item.id == providerId,
      orElse: () => throw StateError('provider_not_found:$providerId'),
    );
    final model = provider.models.firstWhere(
      (item) => item.id == modelId,
      orElse: () => throw StateError('model_not_found:$modelId'),
    );
    if (!settingsRepository.canUseModelForChat(provider, model)) {
      throw StateError('请为对话选择支持文本回复的模型');
    }
    final apiStyle = provider.apiStyle ??
        const ApiProtocolResolver().resolveStyle(provider.baseUrl);
    if (reasoningEffort != null && reasoningEffort != 'auto') {
      final cached = settingsRepository.getModelCapabilityCacheSync(
        providerId: provider.id,
        providerStyle: apiStyle,
        baseUrlFingerprint: provider.baseUrl.trim(),
        modelId: model.id,
      );
      final levels = ModelProfileResolver.resolve(
        providerId: provider.id,
        baseUrl: provider.baseUrl,
        style: apiStyle,
        modelId: model.id,
        model: model,
        provider: cached?.source == ModelCapabilitySourceKind.providerMetadata
            ? cached
            : null,
      ).features.availableReasoningLevels;
      if (!(levels ?? ModelFeatures.standardReasoningLevels)
          .contains(reasoningEffort)) {
        throw ArgumentError.value(reasoningEffort, 'reasoningEffort');
      }
    }
    final sideModel = _resolveExplicitSideModel(provider);
    final updatingEffort = reasoningEffort != null || inheritModelEffort;
    var existing = currentRuntime;
    if (updatingEffort && groupId != draftGroupId) {
      existing =
          await _runtimeConfigRepository?.getByGroup(groupId) ?? existing;
    }
    if (updatingEffort &&
        existing != null &&
        (existing.groupId != groupId ||
            existing.providerId != providerId ||
            existing.modelId != modelId)) {
      throw StateError('会话模型已更改，请重新选择推理强度');
    }
    final canUpdateExisting = updatingEffort && existing != null;
    final runtime = canUpdateExisting
        ? existing.copyWith(
            reasoningEffort: reasoningEffort,
            clearReasoningEffort: inheritModelEffort,
          )
        : SessionRuntimeConfig(
            groupId: groupId,
            providerId: provider.id,
            modelId: model.id,
            providerStyle: apiStyle.toChatTurnProviderStyle(),
            reasoningEffort: reasoningEffort,
            sideProviderId: sideModel == null ? null : provider.id,
            sideModelId: sideModel?.id,
            sideProviderStyle:
                sideModel == null ? null : apiStyle.toChatTurnProviderStyle(),
          );

    if (groupId != draftGroupId) {
      await _runtimeConfigRepository?.upsert(runtime);
    }
    return runtime;
  }

  (LlmProviderConfig, LlmProviderModel)? _resolveRuntimeIfValid({
    required List<LlmProviderConfig> providers,
    required SessionRuntimeConfig? runtime,
  }) {
    if (runtime == null) {
      return null;
    }
    for (final provider in providers) {
      if (provider.id != runtime.providerId) {
        continue;
      }
      for (final model in provider.models) {
        if (model.id == runtime.modelId &&
            _settingsRepository!.canUseModelForChat(provider, model)) {
          return (provider, model);
        }
      }
      return null;
    }
    return null;
  }

  (LlmProviderConfig, LlmProviderModel)? _resolveSelectedRuntime({
    required List<LlmProviderConfig> providers,
    required String? selectedProviderId,
    required String? selectedModelId,
  }) {
    for (final provider in providers) {
      if (provider.id != selectedProviderId) {
        continue;
      }
      for (final model in provider.models) {
        if (model.id == selectedModelId &&
            _settingsRepository!.canUseModelForChat(provider, model)) {
          return (provider, model);
        }
      }
      return _resolveFirstAvailableRuntime([provider]);
    }
    return null;
  }

  (LlmProviderConfig, LlmProviderModel)? _resolveFirstAvailableRuntime(
    List<LlmProviderConfig> providers,
  ) {
    for (final provider in providers) {
      for (final model in provider.models) {
        if (_settingsRepository!.canUseModelForChat(provider, model)) {
          return (provider, model);
        }
      }
    }
    return null;
  }

  LlmProviderModel? _resolveExplicitSideModel(LlmProviderConfig provider) {
    final configuredSideModelId = provider.sideModelId;
    if (configuredSideModelId != null) {
      for (final model in provider.models) {
        if (model.id == configuredSideModelId &&
            _settingsRepository!.canUseModelForChat(provider, model)) {
          return model;
        }
      }
    }
    return null;
  }
}
