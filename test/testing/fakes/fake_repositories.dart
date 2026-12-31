import 'package:ai_chat/models/assistant_display_name.dart';
import 'package:ai_chat/models/chat/turn_presentation.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/models/llm/llm_selection_state.dart';
import 'package:ai_chat/models/llm/model_capability_override.dart';
import 'package:ai_chat/models/llm/resolved_model_capability.dart';
import 'package:ai_chat/models/speech/speech_input_config.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_chat_storage.dart';

/// In-memory [ChatEventRepository] backed by [FakeChatStorage].
///
/// Retains the full append-only sequence semantics of [ChatEventRepository]
/// without requiring SQLite, while exposing [storage] and [recordedEvents]
/// for concise assertions and failure injection.
class FakeChatEventRepository extends ChatEventRepository {
  FakeChatEventRepository({FakeChatStorage? storage})
      : this._(storage ?? FakeChatStorage());

  FakeChatEventRepository._(this.storage) : super(storage);

  final FakeChatStorage storage;

  /// All events appended through this repository (or seeded into [storage]).
  List<ChatEvent> get recordedEvents =>
      List<ChatEvent>.unmodifiable(storage.events);
}

/// In-memory [ChatTurnRepository] backed by [FakeChatStorage].
///
/// Supports full turn lifecycle mutations (`createTurn`, `markCompleted`,
/// `markFailed`, `markCancelled`, `incrementIteration`, etc.) without SQLite.
class FakeChatTurnRepository extends ChatTurnRepository {
  FakeChatTurnRepository({FakeChatStorage? storage})
      : this._(storage ?? FakeChatStorage());

  FakeChatTurnRepository._(this.storage) : super(storage);

  final FakeChatStorage storage;

  /// Direct view of persisted turns keyed by turn ID.
  Map<int, ChatTurn> get turns => storage.turns;
}

/// In-memory [AppSettingsRepository] test double that does not require
/// `SharedPreferences` platform setup.
///
/// Extends [Fake] so rarely used settings methods stay decoupled from tests
/// while common provider, selection, tool policy, skill, theme, and memory
/// accessors work out of the box.
class FakeAppSettingsRepository extends Fake implements AppSettingsRepository {
  FakeAppSettingsRepository({
    List<LlmProviderConfig>? providers,
    LlmSelectionState? selectionState,
    Map<String, dynamic>? additionalConfig,
    String? toolExecutionModeName,
    Set<String>? trustedToolNames,
    Set<String>? blockedToolNames,
    Set<String>? disabledSkillIds,
    this.latestSkillInstallUrl,
    this.themeId,
    TurnPresentationMode turnPresentationMode = TurnPresentationMode.smart,
    String assistantDisplayName = defaultAssistantDisplayName,
    bool useSavedMemory = false,
    bool saveMemoryAutomatically = false,
    this.chatCompletionsAdapterType = 'sdk',
    this.speechInputConfig,
  })  : _providers = List<LlmProviderConfig>.from(
          providers ?? const <LlmProviderConfig>[],
        ),
        _selectionState = selectionState ?? const LlmSelectionState(),
        _additionalConfig = Map<String, dynamic>.from(
          additionalConfig ?? const <String, dynamic>{},
        ),
        _toolExecutionModeName = toolExecutionModeName,
        _trustedToolNames = Set<String>.from(
          trustedToolNames ?? const <String>{},
        ),
        _blockedToolNames = Set<String>.from(
          blockedToolNames ?? const <String>{},
        ),
        _disabledSkillIds = Set<String>.from(
          disabledSkillIds ?? const <String>{},
        ),
        _turnPresentationMode = turnPresentationMode,
        _assistantDisplayName = assistantDisplayName,
        _useSavedMemory = useSavedMemory,
        _saveMemoryAutomatically = saveMemoryAutomatically;

  final List<LlmProviderConfig> _providers;
  LlmSelectionState _selectionState;
  final Map<String, dynamic> _additionalConfig;
  String? _toolExecutionModeName;
  final Set<String> _trustedToolNames;
  final Set<String> _blockedToolNames;
  final Set<String> _disabledSkillIds;
  String? latestSkillInstallUrl;
  String? themeId;
  TurnPresentationMode _turnPresentationMode;
  String _assistantDisplayName;
  bool _useSavedMemory;
  bool _saveMemoryAutomatically;
  ({int recall, int save}) _memoryRevocations = (recall: 0, save: 0);
  String chatCompletionsAdapterType;
  SpeechInputConfig? speechInputConfig;

  final Map<String, bool> _runtimeImageInputSupport = <String, bool>{};
  final Map<String, ResolvedModelCapability> _capabilityCache =
      <String, ResolvedModelCapability>{};

  @override
  bool get useSavedMemory => _useSavedMemory;

  @override
  bool get saveMemoryAutomatically => _saveMemoryAutomatically;

  @override
  ({int recall, int save}) get memoryRevocations => _memoryRevocations;

  @override
  Future<void> saveMemoryAccess({bool? recall, bool? save}) async {
    _memoryRevocations = (
      recall: _memoryRevocations.recall + (recall == false ? 1 : 0),
      save: _memoryRevocations.save + (save == false ? 1 : 0),
    );
    if (recall != null) _useSavedMemory = recall;
    if (save != null) _saveMemoryAutomatically = save;
  }

  @override
  Future<void> ensureSeededProviders() async {}

  @override
  Future<List<LlmProviderConfig>> getProviders() async =>
      List<LlmProviderConfig>.unmodifiable(_providers);

  @override
  LlmProviderConfig withModelReferences(LlmProviderConfig provider) => provider;

  @override
  Future<LlmProviderConfig?> getProviderById(String providerId) async {
    for (final provider in _providers) {
      if (provider.id == providerId) {
        return provider;
      }
    }
    return null;
  }

  @override
  bool canUseModelForChat(LlmProviderConfig provider, LlmProviderModel model) =>
      !model.supportsImageGeneration;

  @override
  bool? supportsModelImageInput(
    LlmProviderConfig provider,
    LlmProviderModel model,
  ) =>
      model.supportsImageInput ? true : null;

  @override
  Future<void> saveProvider(LlmProviderConfig provider) async {
    final index = _providers.indexWhere((item) => item.id == provider.id);
    if (index >= 0) {
      _providers[index] = provider;
    } else {
      _providers.add(provider);
    }
    _normalizeSelectionInPlace();
  }

  @override
  Future<void> deleteProvider(String providerId) async {
    _providers.removeWhere((item) => item.id == providerId);
    _normalizeSelectionInPlace();
  }

  @override
  Future<LlmSelectionState> getSelectionState() async {
    _normalizeSelectionInPlace();
    return _selectionState;
  }

  @override
  Future<void> saveSelectionState(LlmSelectionState selection) async {
    _selectionState = selection;
    _normalizeSelectionInPlace();
  }

  @override
  Future<void> selectProviderAndModel({
    required String providerId,
    required String modelId,
  }) async {
    _selectionState = _selectionState.copyWith(
      selectedProviderId: providerId,
      selectedModelId: modelId,
    );
    _normalizeSelectionInPlace();
  }

  @override
  Future<bool?> getRuntimeImageInputSupport({
    required String providerId,
    required String modelId,
  }) async {
    return _runtimeImageInputSupport['${providerId.trim()}::${modelId.trim()}'];
  }

  @override
  Future<void> saveRuntimeImageInputSupport({
    required String providerId,
    required String modelId,
    required bool supportsImageInput,
  }) async {
    _runtimeImageInputSupport['${providerId.trim()}::${modelId.trim()}'] =
        supportsImageInput;
  }

  @override
  Future<void> saveModelCapabilityCache(
    ResolvedModelCapability capability,
  ) async {
    _capabilityCache[_capabilityKey(
      providerId: capability.providerId,
      providerStyle: capability.providerStyle,
      baseUrlFingerprint: capability.baseUrlFingerprint,
      modelId: capability.modelId,
    )] = capability;
  }

  @override
  Future<ResolvedModelCapability?> getModelCapabilityCache({
    required String providerId,
    required ApiStyle providerStyle,
    required String baseUrlFingerprint,
    required String modelId,
  }) async {
    return getModelCapabilityCacheSync(
      providerId: providerId,
      providerStyle: providerStyle,
      baseUrlFingerprint: baseUrlFingerprint,
      modelId: modelId,
    );
  }

  @override
  ResolvedModelCapability? getModelCapabilityCacheSync({
    required String providerId,
    required ApiStyle providerStyle,
    required String baseUrlFingerprint,
    required String modelId,
  }) {
    return _capabilityCache[_capabilityKey(
      providerId: providerId,
      providerStyle: providerStyle,
      baseUrlFingerprint: baseUrlFingerprint,
      modelId: modelId,
    )];
  }

  @override
  Future<ModelCapabilityOverride?> getSelectedModelCapabilityOverride() async =>
      getSelectedModelCapabilityOverrideSync();

  @override
  ModelCapabilityOverride? getSelectedModelCapabilityOverrideSync() {
    final (_, model) = _resolveSelected();
    return model?.capabilityOverride;
  }

  @override
  String? getSelectedModelIdSync() {
    final (_, model) = _resolveSelected();
    return model?.id;
  }

  @override
  Future<String?> getThemeId() async => getThemeIdSync();

  @override
  String? getThemeIdSync() {
    final trimmed = themeId?.trim();
    return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
  }

  @override
  Future<void> saveThemeId(String themeId) async {
    this.themeId = themeId.trim();
  }

  @override
  TurnPresentationMode get turnPresentationMode => _turnPresentationMode;

  @override
  Future<void> saveTurnPresentationMode(TurnPresentationMode mode) async {
    _turnPresentationMode = mode;
  }

  @override
  String get assistantDisplayName => _assistantDisplayName;

  @override
  Future<String> saveAssistantDisplayName(
    String raw, {
    bool Function()? canWrite,
  }) async {
    final normalized = normalizeAssistantDisplayName(raw);
    if (canWrite?.call() == false) {
      throw StateError('Assistant display name editor is no longer active');
    }
    _assistantDisplayName = normalized;
    return normalized;
  }

  @override
  Future<String> getApiKey() async => (await getLlmConfig()).apiKey;

  @override
  Future<String> getBaseUrl() async => (await getLlmConfig()).apiUrl;

  @override
  Future<String> getModel() async => (await getLlmConfig()).model;

  @override
  Future<SpeechInputConfig?> getSpeechInputConfig() async => speechInputConfig;

  @override
  Future<Map<String, dynamic>> getAdditionalConfig() async =>
      Map<String, dynamic>.from(_additionalConfig);

  @override
  Future<void> saveAdditionalConfigValue({
    required String key,
    required String? value,
  }) async {
    final trimmedKey = key.trim();
    final trimmedValue = value?.trim();
    if (trimmedValue == null || trimmedValue.isEmpty) {
      _additionalConfig.remove(trimmedKey);
    } else {
      _additionalConfig[trimmedKey] = trimmedValue;
    }
  }

  @override
  Future<void> saveImageGenerationSelection({
    required String providerId,
    required String modelId,
  }) async {
    _additionalConfig['image_generation.default_provider_id'] =
        providerId.trim();
    _additionalConfig['image_generation.default_model_id'] = modelId.trim();
  }

  @override
  Future<LLMConfig> getLlmConfig() async {
    final (provider, model) = _resolveSelected();
    if (provider == null) {
      throw Exception('请先在设置中新增提供方');
    }
    if (model == null) {
      throw Exception('请先在设置中为当前提供方配置模型');
    }
    final resolvedApiStyle = provider.apiStyle ??
        const ApiProtocolResolver().resolveStyle(provider.baseUrl);
    return LLMConfig(
      apiKey: provider.apiKey,
      apiUrl: provider.baseUrl,
      model: model.id,
      apiStyle: resolvedApiStyle,
      modelSettings: model,
      additionalConfig: <String, dynamic>{
        ..._additionalConfig,
        'llm.selected_provider_id': provider.id,
        'llm.selected_model_id': model.id,
        'llm.selected_api_style': resolvedApiStyle.name,
        'llm.selected_base_url': provider.baseUrl,
        'llm.selected_model_supports_image_input':
            supportsModelImageInput(provider, model),
        'llm.runtime_selected_model_supports_image_input':
            await getRuntimeImageInputSupport(
          providerId: provider.id,
          modelId: model.id,
        ),
      },
    );
  }

  @override
  Future<void> saveLlmConfig({
    required String apiKey,
    required String baseUrl,
    required String model,
  }) async {
    final trimmedModel = model.trim();
    final provider = LlmProviderConfig(
      id: _selectionState.selectedProviderId ?? 'default-provider',
      name: 'Default Provider',
      apiKey: apiKey.trim(),
      baseUrl: baseUrl.trim(),
      models: <LlmProviderModel>[
        LlmProviderModel(
          id: trimmedModel.isEmpty ? 'default-model' : trimmedModel,
          name: trimmedModel.isEmpty ? 'default-model' : trimmedModel,
        ),
      ],
    );
    await saveProvider(provider);
    await selectProviderAndModel(
      providerId: provider.id,
      modelId: provider.models.first.id,
    );
  }

  @override
  Future<String?> getToolExecutionModeName() async => _toolExecutionModeName;

  @override
  Future<void> saveToolExecutionModeName(String modeName) async {
    _toolExecutionModeName = modeName.trim();
  }

  @override
  Future<Set<String>> getTrustedToolNames() async =>
      Set<String>.from(_trustedToolNames);

  @override
  Future<void> addTrustedToolName(String toolName) async {
    _trustedToolNames.add(toolName.trim());
  }

  @override
  Future<void> removeTrustedToolName(String toolName) async {
    _trustedToolNames.remove(toolName.trim());
  }

  @override
  Future<Set<String>> getBlockedToolNames() async =>
      Set<String>.from(_blockedToolNames);

  @override
  Future<void> addBlockedToolName(String toolName) async {
    _blockedToolNames.add(toolName.trim());
  }

  @override
  Future<void> removeBlockedToolName(String toolName) async {
    _blockedToolNames.remove(toolName.trim());
  }

  @override
  Future<Set<String>> getDisabledSkillIds() async =>
      Set<String>.from(_disabledSkillIds);

  @override
  Future<void> disableSkillId(String skillId) async {
    final trimmed = skillId.trim();
    if (trimmed.isNotEmpty) {
      _disabledSkillIds.add(trimmed);
    }
  }

  @override
  Future<void> enableSkillId(String skillId) async {
    _disabledSkillIds.remove(skillId.trim());
  }

  @override
  Future<String?> getLatestSkillInstallUrl() async => latestSkillInstallUrl;

  @override
  Future<void> saveLatestSkillInstallUrl(String url) async {
    final trimmed = url.trim();
    latestSkillInstallUrl = trimmed.isEmpty ? null : trimmed;
  }

  @override
  Future<String> getChatCompletionsAdapterType() async =>
      chatCompletionsAdapterType;

  @override
  Future<void> setChatCompletionsAdapterType(String type) async {
    chatCompletionsAdapterType = type;
  }

  void _normalizeSelectionInPlace() {
    final (provider, model) = _resolveSelected();
    _selectionState = LlmSelectionState(
      selectedProviderId: provider?.id,
      selectedModelId: model?.id,
    );
  }

  (LlmProviderConfig?, LlmProviderModel?) _resolveSelected() {
    if (_providers.isEmpty) {
      return (null, null);
    }
    LlmProviderConfig provider = _providers.first;
    final selectedProviderId = _selectionState.selectedProviderId;
    if (selectedProviderId != null) {
      for (final candidate in _providers) {
        if (candidate.id == selectedProviderId) {
          provider = candidate;
          break;
        }
      }
    }
    final models = provider.models
        .where((model) => canUseModelForChat(provider, model))
        .toList(growable: false);
    if (models.isEmpty) {
      return (provider, null);
    }
    final selectedModelId = _selectionState.selectedModelId;
    if (selectedModelId != null) {
      for (final model in models) {
        if (model.id == selectedModelId) {
          return (provider, model);
        }
      }
    }
    return (provider, models.first);
  }

  static String _capabilityKey({
    required String providerId,
    required ApiStyle providerStyle,
    required String baseUrlFingerprint,
    required String modelId,
  }) {
    return '${providerId.trim()}::${providerStyle.name}::'
        '${baseUrlFingerprint.trim()}::${modelId.trim()}';
  }
}
