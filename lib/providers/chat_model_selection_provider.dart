import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/llm/api_protocol_resolver.dart';
import '../models/llm/llm_provider_config.dart';
import '../models/llm/llm_provider_model.dart';
import '../models/llm/model_capability_source_kind.dart';
import '../models/llm/model_features.dart';
import '../repositories/app_settings_repository.dart';
import '../services/model_profile_resolver.dart';
import '../services/session_runtime_config_service.dart';
import 'chat_collection_providers.dart';
import 'chat_dependency_providers.dart';

/// One selection for the navigation title, provider menu and attachment warning.
class ChatModelSelection {
  const ChatModelSelection._({
    required this.providers,
    required this.modelsByProvider,
    required this.provider,
    required this.model,
    required this.label,
    required this.select,
    required this.selectForSession,
    required this.reasoningEffort,
    required this.reasoningLevels,
    required this.setReasoningEffort,
  });

  /// Local providers with chat choices in the user's configured order.
  final List<LlmProviderConfig> providers;

  /// Eligible models per provider. Configuration and image selectors use the full catalog.
  final Map<String, List<LlmProviderModel>> modelsByProvider;

  /// Provider to display when the picker opens.
  final LlmProviderConfig? provider;

  /// Null if the selected model is no longer available.
  final LlmProviderModel? model;

  /// Visible model title, including a missing-model warning where appropriate.
  final String label;

  /// Assign a specific model to the conversation that opened the picker.
  final Future<void> Function(String providerId, String modelId) select;

  /// Updates the owning session without changing the app's last-used model.
  final Future<void> Function(String providerId, String modelId)
      selectForSession;

  /// Null means the conversation inherits the model's default.
  final String? reasoningEffort;

  /// Null means the provider has not declared its levels.
  final List<String>? reasoningLevels;

  /// The off position when supported, automatic, then the model's levels.
  List<String> get reasoningChoices {
    final supported = reasoningLevels ?? ModelFeatures.standardReasoningLevels;
    return <String>{
      if (supported.contains('none')) 'none',
      'auto',
      ...ModelFeatures.standardReasoningLevels.where(supported.contains),
      ...supported,
    }.toList(growable: false);
  }

  /// The session override or the model's configured level when it is usable.
  /// Automatic leaves the level to the provider.
  String get effectiveReasoningEffort {
    final effort = reasoningEffort ?? model?.reasoningEffort ?? 'auto';
    final supported = reasoningLevels ?? ModelFeatures.standardReasoningLevels;
    return supported.contains(effort) ? effort : 'auto';
  }

  /// Updates only the conversation that opened the picker.
  final Future<void> Function(String effort) setReasoningEffort;
}

/// Refresh on session, runtime or settings changes, not on every draft edit.
final chatModelSelectionProvider =
    FutureProvider.autoDispose<ChatModelSelection?>((ref) async {
  final owner = ref.watch(currentGroupProvider
      .select((g) => (g?.id, g?.isLocal, g?.id == null ? g?.createdAt : null)));
  if (owner.$2 == false) return null;
  final runtime = ref.watch(currentSessionRuntimeConfigProvider);
  final AppSettingsRepository repository;
  try {
    repository = ref.watch(appSettingsRepositoryProvider);
  } on UnimplementedError {
    // The navigation is visible before the bootstrap runtime is installed.
    return null;
  }
  var active = true;
  ref.onDispose(() => active = false);
  final storedProviders = await repository.getProviders();
  final modelsByProvider = {
    for (final provider in storedProviders)
      provider.id: provider.models
          .where((model) => repository.canUseModelForChat(provider, model))
          .toList(growable: false),
  };
  final providers = storedProviders
      .where((provider) => modelsByProvider[provider.id]!.isNotEmpty)
      .toList(growable: false);
  final saved = runtime == null ? await repository.getSelectionState() : null;
  final providerId = runtime?.providerId ?? saved?.selectedProviderId;
  final modelId = runtime?.modelId ?? saved?.selectedModelId;
  final provider = providers.where((p) => p.id == providerId).firstOrNull ??
      providers.firstOrNull;
  final available =
      modelsByProvider[provider?.id] ?? const <LlmProviderModel>[];
  final exact = available.where((m) => m.id == modelId).firstOrNull;
  // A removed runtime must not silently appear to be the first listed model.
  final missing =
      runtime != null && (provider?.id != runtime.providerId || exact == null);
  final model = missing ? null : exact ?? available.firstOrNull;
  final style = provider == null
      ? null
      : provider.apiStyle ??
          const ApiProtocolResolver().resolveStyle(provider.baseUrl);
  final cached = model == null || provider == null || style == null
      ? null
      : repository.getModelCapabilityCacheSync(
          providerId: provider.id,
          providerStyle: style,
          baseUrlFingerprint: provider.baseUrl.trim(),
          modelId: model.id,
        );
  final levels = model == null || provider == null || style == null
      ? null
      : ModelProfileResolver.resolve(
          providerId: provider.id,
          baseUrl: provider.baseUrl,
          style: style,
          modelId: model.id,
          model: model,
          provider: cached?.source == ModelCapabilitySourceKind.providerMetadata
              ? cached
              : null,
        ).features.availableReasoningLevels;
  Future<void> assignModel(
    String providerId,
    String modelId, {
    required bool remember,
  }) async {
    if (!active) return;
    final updated =
        await ref.read(sessionRuntimeConfigServiceProvider).updateRuntime(
              groupId: owner.$1 ?? SessionRuntimeConfigService.draftGroupId,
              providerId: providerId,
              modelId: modelId,
            );
    if (!active) return;
    ref.read(currentSessionRuntimeConfigProvider.notifier).state = updated;
    if (remember) {
      await repository.selectProviderAndModel(
          providerId: providerId, modelId: modelId);
    }
  }

  return ChatModelSelection._(
    providers: providers,
    modelsByProvider: modelsByProvider,
    provider: provider,
    model: model,
    label: missing ? '${runtime.modelId} · 不可用' : model?.displayName ?? '未配置模型',
    reasoningEffort: runtime?.reasoningEffort,
    reasoningLevels: levels,
    setReasoningEffort: (effort) async {
      if (!active || provider == null || model == null) return;
      final updated =
          await ref.read(sessionRuntimeConfigServiceProvider).updateRuntime(
                groupId: owner.$1 ?? SessionRuntimeConfigService.draftGroupId,
                providerId: provider.id,
                modelId: model.id,
                reasoningEffort: effort,
                currentRuntime: runtime,
              );
      if (!active) return;
      ref.read(currentSessionRuntimeConfigProvider.notifier).state = updated;
    },
    select: (providerId, modelId) =>
        assignModel(providerId, modelId, remember: true),
    selectForSession: (providerId, modelId) =>
        assignModel(providerId, modelId, remember: false),
  );
});

/// Warn only when the active model is known to lack image support.
final chatModelImageUnsupportedProvider = Provider.autoDispose<bool>((ref) =>
    ref
        .watch(chatModelSelectionProvider)
        .asData
        ?.value
        ?.model
        ?.supportsImageInput ==
    false);
