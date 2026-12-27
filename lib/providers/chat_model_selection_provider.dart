import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/chat_group.dart';
import '../models/llm/llm_provider_config.dart';
import '../models/llm/llm_provider_model.dart';
import '../repositories/app_settings_repository.dart';
import '../services/session_runtime_config_service.dart';
import 'chat_collection_providers.dart';
import 'chat_dependency_providers.dart';

/// One selection for the navigation title, provider menu and attachment warning.
class ChatModelSelection {
  const ChatModelSelection._({
    required this.providers,
    required this.provider,
    required this.model,
    required this.label,
    required this.select,
  });

  /// Local providers in the user's configured order.
  final List<LlmProviderConfig> providers;

  /// Provider to display when the picker opens.
  final LlmProviderConfig? provider;

  /// Null if the selected model is no longer available.
  final LlmProviderModel? model;

  /// Visible model title, including a missing-model warning where appropriate.
  final String label;

  /// Assign a specific model to the conversation that opened the picker.
  final Future<void> Function(String providerId, String modelId) select;
}

/// Refresh on session, runtime or settings changes, not on every draft edit.
final chatModelSelectionProvider =
    FutureProvider.autoDispose<ChatModelSelection?>((ref) async {
  final owner =
      ref.watch(currentGroupProvider.select((g) => (g?.id, g?.backendId)));
  if (owner.$2 != null && owner.$2 != localAgentBackendId) return null;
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
  final providers = await repository.getProviders();
  final saved = runtime == null ? await repository.getSelectionState() : null;
  final providerId = runtime?.providerId ?? saved?.selectedProviderId;
  final modelId = runtime?.modelId ?? saved?.selectedModelId;
  final provider = providers.where((p) => p.id == providerId).firstOrNull ??
      providers.firstOrNull;
  final exact = provider?.models.where((m) => m.id == modelId).firstOrNull;
  // A removed runtime must not silently appear to be the first listed model.
  final missing =
      runtime != null && (provider?.id != runtime.providerId || exact == null);
  final model = missing ? null : exact ?? provider?.models.firstOrNull;
  return ChatModelSelection._(
    providers: providers,
    provider: provider,
    model: model,
    label: missing ? '${runtime.modelId} · 不可用' : model?.displayName ?? '未配置模型',
    select: (providerId, modelId) async {
      if (!active) return;
      final updated =
          await ref.read(sessionRuntimeConfigServiceProvider).updateRuntime(
                groupId: owner.$1 ?? SessionRuntimeConfigService.draftGroupId,
                providerId: providerId,
                modelId: modelId,
              );
      if (!active) return;
      ref.read(currentSessionRuntimeConfigProvider.notifier).state = updated;
      await repository.selectProviderAndModel(
          providerId: providerId, modelId: modelId);
    },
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
