import '../utils/serial_operations.dart';

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/assistant_display_name.dart';
import '../models/chat/turn_presentation.dart';
import '../models/llm/llm_config.dart';
import '../models/llm/model_capability_override.dart';
import '../models/llm/model_capability_source_kind.dart';
import '../models/llm/resolved_model_capability.dart';
import '../models/llm/api_protocol_resolver.dart';
import '../models/llm/llm_provider_config.dart';
import '../models/llm/llm_provider_model.dart';
import '../models/llm/llm_selection_state.dart';
import '../models/mcp/remote_mcp_server.dart';
import '../models/skill/bundled_skill.dart';
import '../models/skill/skill_catalog_entry.dart';
import '../models/speech/speech_input_config.dart';
import '../services/image_generation_config_resolver.dart';
import '../services/model_profile_resolver.dart';
import '../services/models_dev_catalog.dart';
import 'llm_local_defaults.dart';
import 'model_recommendation_recovery_repository.dart';

class AppSettingsRepository {
  static const String _providersJsonKey = 'llm.providers_json';
  static const String _selectionJsonKey = 'llm.selection_json';
  static const String _providersSeededKey = 'llm.providers_seeded';
  static const String _toolExecutionModeKey = 'tool.execution_mode';
  static const String _trustedToolNamesKey = 'tool.trusted_names';
  static const String _blockedToolNamesKey = 'tool.blocked_names';
  static const String _disabledSkillIdsKey = 'skills.disabled_ids';
  static const String _latestSkillInstallUrlKey = 'skills.latest_install_url';
  static const String _remoteMcpServersJsonKey = 'mcp.remote_servers_json';
  static const String _chatCompletionsAdapterKey =
      'llm.chat_completions_adapter';
  static const _turnPresentationKey = 'appearance.turn_presentation';
  static const _assistantDisplayNameKey = 'assistant.display_name';
  static const String _themeIdKey = 'appearance.theme_id';
  static const String _uiFontIdKey = 'appearance.ui_font_id';
  static const String _additionalConfigJsonKey = 'llm.additional_config_json';
  static const String _runtimeImageInputSupportKey =
      'llm.runtime_image_input_support_json';
  static const String _modelCapabilityCacheKey =
      'llm.model_capability_cache_json';
  static const String _legacyApiKeyKey = 'llm.api_key';
  static const String _legacyBaseUrlKey = 'llm.base_url';
  static const String _legacyModelKey = 'llm.model';
  static const String _defaultProviderId = 'default-provider';
  static const String _defaultModelName = 'default-model';

  final SharedPreferences _preferences;

  /// Shared reference catalog for settings and runtime capability resolution.
  final ModelsDevCatalog modelsDevCatalog;
  static final _writesByPreferences = Expando<SerialOperations>();
  SerialOperations get _writes =>
      _writesByPreferences[_preferences] ??= SerialOperations();
  final Future<LlmLocalDefaults?> Function()? _localDefaultsLoader;
  Future<LlmLocalDefaults?>? _cachedLocalDefaults;

  /// Stores editable recommendation checkpoints separately from connection data.
  late final recommendationRecovery =
      ModelRecommendationRecoveryRepository(_preferences);

  AppSettingsRepository(
    this._preferences, {
    Future<LlmLocalDefaults?> Function()? localDefaultsLoader,
    ModelsDevCatalog? modelsDevCatalog,
  })  : modelsDevCatalog =
            modelsDevCatalog ?? ModelsDevCatalog(preferences: _preferences),
        _localDefaultsLoader =
            localDefaultsLoader ?? const AssetLlmLocalDefaultsLoader().load;

  /// Opt in to sending bounded topic hints and user text for side-model recall.
  bool get useSavedMemory => _preferences.getBool('memory.recall') ?? false;

  /// Allow the side model to propose durable notes after successful turns.
  bool get saveMemoryAutomatically =>
      _preferences.getBool('memory.auto_save') ?? false;

  // In-flight work is local to the process. Repositories backed by the same
  // preferences must agree when permission was revoked and granted again.
  static final _memoryRevocations = Expando<({int recall, int save})>();

  /// Independent generations for pending memory selections and writes.
  ({int recall, int save}) get memoryRevocations =>
      _memoryRevocations[_preferences] ?? (recall: 0, save: 0);

  /// Store independent consent for retrieval and automatic formation.
  Future<void> saveMemoryAccess({bool? recall, bool? save}) async {
    final previous = memoryRevocations;
    _memoryRevocations[_preferences] = (
      recall: previous.recall + (recall == false ? 1 : 0),
      save: previous.save + (save == false ? 1 : 0),
    );
    await Future.wait([
      if (recall != null) _preferences.setBool('memory.recall', recall),
      if (save != null) _preferences.setBool('memory.auto_save', save),
    ]);
  }

  Future<LlmLocalDefaults?> _getLocalDefaults() {
    return _cachedLocalDefaults ??=
        _localDefaultsLoader?.call() ?? Future.value(null);
  }

  Future<void> ensureSeededProviders() async {
    final existingProviders = _readProvidersFromPreferences();
    if (_preferences.getBool(_providersSeededKey) == true &&
        existingProviders.isNotEmpty) {
      await _backfillProviderApiStyles(existingProviders);
      return;
    }

    final defaults = await _getLocalDefaults();
    if (defaults == null || defaults.providers.isEmpty) {
      return;
    }

    await _writeProviders(defaults.providers);
    final defaultProvider = defaults.providers.first;
    final seededModelId = defaults.defaultModelId ??
        (defaultProvider.models.isEmpty
            ? null
            : defaultProvider.models.first.id);
    await _writeSelection(
      LlmSelectionState(
        selectedProviderId: defaults.defaultProviderId ?? defaultProvider.id,
        selectedModelId: seededModelId,
      ),
    );
    await _preferences.setBool(_providersSeededKey, true);
  }

  Future<List<LlmProviderConfig>> getProviders() async {
    await ensureSeededProviders();
    return _readProvidersFromPreferences();
  }

  List<LlmProviderConfig> _readProvidersFromPreferences() {
    final raw = _preferences.getString(_providersJsonKey);
    if (raw == null || raw.trim().isEmpty) {
      return const [];
    }

    final decoded = jsonDecode(raw);
    if (decoded is! List) {
      return const [];
    }

    return decoded
        .whereType<Map>()
        .map((item) =>
            LlmProviderConfig.fromJson(Map<String, dynamic>.from(item)))
        .where(
          (item) =>
              item.id.isNotEmpty &&
              item.name.isNotEmpty &&
              item.baseUrl.isNotEmpty,
        )
        .map(withModelReferences)
        .toList(growable: false);
  }

  /// Attaches current reference facts without writing them into provider data.
  LlmProviderConfig withModelReferences(LlmProviderConfig provider) {
    if (Uri.tryParse(provider.baseUrl) == null) return provider;
    final style = const ApiProtocolResolver()
        .resolveStyle(provider.baseUrl, configuredStyle: provider.apiStyle);
    return LlmProviderConfig(
      id: provider.id,
      name: provider.name,
      apiKey: provider.apiKey,
      baseUrl: provider.baseUrl,
      apiStyle: provider.apiStyle,
      sideModelId: provider.sideModelId,
      models: [
        for (final model in provider.models)
          modelsDevCatalog.annotate(provider.baseUrl, style, model),
      ],
    );
  }

  Future<LlmProviderConfig?> getProviderById(String providerId) async {
    final providers = await getProviders();
    for (final provider in providers) {
      if (provider.id == providerId) {
        return provider;
      }
    }
    return null;
  }

  /// Resolves the latest known facts for a model on this exact connection.
  ResolvedModelCapability resolveModelProfile(
      LlmProviderConfig provider, LlmProviderModel model) {
    final url = provider.baseUrl.trim();
    final style = provider.apiStyle ??
        (Uri.tryParse(url) == null
            ? ApiStyle.chatCompletions
            : const ApiProtocolResolver().resolveStyle(url));
    final cached = getModelCapabilityCacheSync(
      providerId: provider.id,
      providerStyle: style,
      baseUrlFingerprint: url,
      modelId: model.id,
    );
    return ModelProfileResolver.resolve(
      providerId: provider.id,
      baseUrl: url,
      style: style,
      modelId: model.id,
      model: modelsDevCatalog.annotate(url, style, model),
      provider: cached?.source == ModelCapabilitySourceKind.providerMetadata
          ? cached
          : null,
    );
  }

  /// Shared eligibility for local chat and text side models.
  bool canUseModelForChat(LlmProviderConfig provider, LlmProviderModel model) =>
      ModelProfileResolver.allowsChatOutput(
          model.id, resolveModelProfile(provider, model).features,
          imageGenerationConfigured: model.supportsImageGeneration);

  /// Null means the current connection has no image input declaration.
  bool? supportsModelImageInput(
          LlmProviderConfig provider, LlmProviderModel model) =>
      resolveModelProfile(provider, model)
          .features
          .inputModalities
          ?.contains('image') ??
      (model.supportsImageInput ? true : null);

  Future<void> saveProvider(LlmProviderConfig provider) =>
      _writes.run(() async {
        final previous = await getProviders();
        final providers = [...previous];
        final index = providers.indexWhere((item) => item.id == provider.id);
        if (index >= 0) {
          providers[index] = provider;
        } else {
          providers.add(provider);
        }

        await _writeProviderEdits(previous, providers);

        final selection = await _normalizeSelection(
          await getSelectionState(),
          providers: providers,
        );
        await _writeSelection(selection);
      });

  Future<void> deleteProvider(String providerId) => _writes.run(() async {
        final providers = (await getProviders())
            .where((item) => item.id != providerId)
            .toList(growable: false);
        if (await _writeProviders(providers)) {
          await recommendationRecovery.clear(providerId);
        }
        final selection = await _normalizeSelection(
          await getSelectionState(),
          providers: providers,
        );
        await _writeSelection(selection);
      });

  /// Saves one model from a focused editor without replacing other catalog rows.
  Future<LlmProviderConfig> saveProviderModel({
    required LlmProviderConfig baseline,
    required LlmProviderModel model,
    required bool adding,
  }) =>
      _writes.run(() async {
        final previous = await getProviders();
        final providers = [...previous];
        final providerIndex = providers.indexWhere((p) => p.id == baseline.id);
        if (providerIndex < 0) throw StateError('供应商已移除');
        final current = providers[providerIndex];
        if (current.apiKey != baseline.apiKey ||
            current.baseUrl != baseline.baseUrl ||
            current.apiStyle != baseline.apiStyle) {
          throw StateError('供应商连接已更改');
        }
        final models = [...current.models];
        final modelIndex = models.indexWhere((m) => m.id == model.id);
        if (adding) {
          if (modelIndex >= 0) throw StateError('模型已存在');
          models.add(model);
        } else {
          final original =
              baseline.models.where((m) => m.id == model.id).firstOrNull;
          if (modelIndex < 0 ||
              original == null ||
              jsonEncode(models[modelIndex].toJson()) !=
                  jsonEncode(original.toJson())) {
            throw StateError('模型已更改');
          }
          models[modelIndex] = model;
        }
        final updated = LlmProviderConfig(
          id: current.id,
          name: current.name,
          apiKey: current.apiKey,
          baseUrl: current.baseUrl,
          apiStyle: current.apiStyle,
          models: models,
          sideModelId: current.sideModelId,
        );
        providers[providerIndex] = updated;
        await _writeProviderEdits(previous, providers);
        await getSelectionState();
        return updated;
      });

  /// Writes a checkpoint only while its target provider is still saved.
  Future<bool> saveModelRecommendationCheckpoint(
          String providerId, ModelRecommendationCheckpoint checkpoint) =>
      _writes.run(() async {
        if (!_readProvidersFromPreferences()
            .any((item) => item.id == providerId)) {
          return false;
        }
        return recommendationRecovery.write(providerId, checkpoint);
      });

  /// Adds models to the latest saved provider in the same write queue as
  /// settings edits and deletion. [buildAdditions] may reject a stale provider.
  /// Returns false when the selected models are already present.
  Future<bool> appendProviderModels({
    required String providerId,
    required Iterable<LlmProviderModel> Function(LlmProviderConfig current)
        buildAdditions,
  }) =>
      _writes.run(() async {
        final previous = _readProvidersFromPreferences();
        final providers = [...previous];
        final index = providers.indexWhere((item) => item.id == providerId);
        if (index < 0) throw StateError('Provider no longer exists');
        final current = providers[index];
        final existingIds = current.models.map((model) => model.id).toSet();
        final additions = buildAdditions(current)
            .where((model) => existingIds.add(model.id))
            .toList(growable: false);
        if (additions.isEmpty) return false;
        providers[index] = LlmProviderConfig(
          id: current.id,
          name: current.name,
          apiKey: current.apiKey,
          baseUrl: current.baseUrl,
          apiStyle: current.apiStyle,
          models: [...current.models, ...additions],
          sideModelId: current.sideModelId,
        );
        await _writeProviderEdits(previous, providers);
        return true;
      });

  Future<LlmSelectionState> getSelectionState() async {
    await ensureSeededProviders();
    final raw = _preferences.getString(_selectionJsonKey);
    if (raw == null || raw.trim().isEmpty) {
      final normalized = await _normalizeSelection(const LlmSelectionState());
      if (normalized.selectedProviderId != null ||
          normalized.selectedModelId != null) {
        await _writeSelection(normalized);
      }
      return normalized;
    }

    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) {
      final normalized = await _normalizeSelection(const LlmSelectionState());
      await _writeSelection(normalized);
      return normalized;
    }

    final stored = LlmSelectionState.fromJson(decoded);
    final normalized = await _normalizeSelection(stored);
    if (normalized.selectedProviderId != stored.selectedProviderId ||
        normalized.selectedModelId != stored.selectedModelId) {
      await _writeSelection(normalized);
    }
    return normalized;
  }

  Future<void> saveSelectionState(LlmSelectionState selection) async {
    final normalized = await _normalizeSelection(selection);
    await _writeSelection(normalized);
  }

  Future<bool?> getRuntimeImageInputSupport({
    required String providerId,
    required String modelId,
  }) async {
    final raw = _preferences.getString(_runtimeImageInputSupportKey);
    if (raw == null || raw.trim().isEmpty) {
      return null;
    }
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) {
      return null;
    }
    final value = decoded[_runtimeImageInputSupportEntryKey(
      providerId: providerId,
      modelId: modelId,
    )];
    return value is bool ? value : null;
  }

  Future<void> saveRuntimeImageInputSupport({
    required String providerId,
    required String modelId,
    required bool supportsImageInput,
  }) =>
      _writes.run(() async {
        final raw = _preferences.getString(_runtimeImageInputSupportKey);
        final nextMap = <String, dynamic>{};
        if (raw != null && raw.trim().isNotEmpty) {
          final decoded = jsonDecode(raw);
          if (decoded is Map<String, dynamic>) {
            nextMap.addAll(decoded);
          }
        }
        nextMap[_runtimeImageInputSupportEntryKey(
          providerId: providerId,
          modelId: modelId,
        )] = supportsImageInput;
        await _preferences.setString(
          _runtimeImageInputSupportKey,
          jsonEncode(nextMap),
        );
      });

  Future<void> saveModelCapabilityCache(
    ResolvedModelCapability capability,
  ) =>
      _writes.run(() async {
        final raw = _preferences.getString(_modelCapabilityCacheKey);
        final nextMap = <String, dynamic>{};
        if (raw != null && raw.trim().isNotEmpty) {
          final decoded = jsonDecode(raw);
          if (decoded is Map<String, dynamic>) {
            nextMap.addAll(decoded);
          }
        }
        nextMap[_modelCapabilityCacheEntryKey(
          providerId: capability.providerId,
          providerStyle: capability.providerStyle,
          baseUrlFingerprint: capability.baseUrlFingerprint,
          modelId: capability.modelId,
        )] = capability.toJson();
        await _preferences.setString(
          _modelCapabilityCacheKey,
          jsonEncode(nextMap),
        );
      });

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

  ResolvedModelCapability? getModelCapabilityCacheSync({
    required String providerId,
    required ApiStyle providerStyle,
    required String baseUrlFingerprint,
    required String modelId,
  }) {
    final raw = _preferences.getString(_modelCapabilityCacheKey);
    if (raw == null || raw.trim().isEmpty) {
      return null;
    }
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) {
      return null;
    }
    final value = decoded[_modelCapabilityCacheEntryKey(
      providerId: providerId,
      providerStyle: providerStyle,
      baseUrlFingerprint: baseUrlFingerprint,
      modelId: modelId,
    )];
    if (value is! Map<String, dynamic>) {
      return null;
    }
    final capability = ResolvedModelCapability.fromJson(value);
    if (capability.providerId.isEmpty ||
        capability.baseUrlFingerprint.isEmpty ||
        capability.modelId.isEmpty) {
      return null;
    }
    return capability;
  }

  Future<ModelCapabilityOverride?> getSelectedModelCapabilityOverride() async {
    final providers = await getProviders();
    if (providers.isEmpty) {
      return null;
    }
    final selection = await getSelectionState();
    final resolvedProvider = _resolveProvider(
      providers,
      selection.selectedProviderId,
    );
    if (resolvedProvider == null) {
      return null;
    }
    final resolvedModel = _resolveModel(
      resolvedProvider,
      selection.selectedModelId,
    );
    return resolvedModel?.capabilityOverride;
  }

  ModelCapabilityOverride? getSelectedModelCapabilityOverrideSync() {
    final providers = _readProvidersFromPreferences();
    if (providers.isEmpty) {
      return null;
    }
    final raw = _preferences.getString(_selectionJsonKey);
    final selection = raw == null || raw.trim().isEmpty
        ? const LlmSelectionState()
        : (() {
            final decoded = jsonDecode(raw);
            if (decoded is! Map<String, dynamic>) {
              return const LlmSelectionState();
            }
            return LlmSelectionState.fromJson(decoded);
          })();
    final (_, resolvedModel) = _resolveChatSelection(providers, selection);
    return resolvedModel?.capabilityOverride;
  }

  String? getSelectedModelIdSync() {
    final providers = _readProvidersFromPreferences();
    if (providers.isEmpty) {
      return null;
    }
    final raw = _preferences.getString(_selectionJsonKey);
    final selection = raw == null || raw.trim().isEmpty
        ? const LlmSelectionState()
        : (() {
            final decoded = jsonDecode(raw);
            if (decoded is! Map<String, dynamic>) {
              return const LlmSelectionState();
            }
            return LlmSelectionState.fromJson(decoded);
          })();
    final (_, resolvedModel) = _resolveChatSelection(providers, selection);
    final modelId = resolvedModel?.id.trim();
    if (modelId == null || modelId.isEmpty) {
      return null;
    }
    return modelId;
  }

  Future<String?> getThemeId() async {
    return getThemeIdSync();
  }

  /// Only the reading preference persists, never a particular turn's disclosure.
  TurnPresentationMode get turnPresentationMode =>
      _preferences.getString(_turnPresentationKey) ==
              TurnPresentationMode.detailed.name
          ? TurnPresentationMode.detailed
          : TurnPresentationMode.smart;

  Future<void> saveTurnPresentationMode(TurnPresentationMode mode) async {
    await _preferences.setString(_turnPresentationKey, mode.name);
  }

  /// The installation-wide name of the dedicated personal assistant.
  String get assistantDisplayName {
    final saved = _preferences.get(_assistantDisplayNameKey);
    if (saved is! String) return defaultAssistantDisplayName;
    try {
      return normalizeAssistantDisplayName(saved);
    } on ArgumentError {
      return defaultAssistantDisplayName;
    }
  }

  /// Persists a display name without changing the owning assistant conversation.
  Future<String> saveAssistantDisplayName(
    String raw, {
    bool Function()? canWrite,
  }) =>
      _writes.run(() async {
        final name = normalizeAssistantDisplayName(raw);
        if (canWrite?.call() == false) {
          throw StateError('Assistant display name editor is no longer active');
        }
        try {
          final saved = name == defaultAssistantDisplayName
              ? await _preferences.remove(_assistantDisplayNameKey)
              : await _preferences.setString(_assistantDisplayNameKey, name);
          if (!saved) throw StateError('Could not save assistant display name');
        } catch (_) {
          await _preferences.reload();
          rethrow;
        }
        return name;
      });

  String? getThemeIdSync() {
    final value = _preferences.getString(_themeIdKey)?.trim();
    if (value == null || value.isEmpty) {
      return null;
    }
    return value;
  }

  Future<void> saveThemeId(String themeId) async {
    await _preferences.setString(_themeIdKey, themeId.trim());
  }

  Future<String?> getUiFontId() async {
    return getUiFontIdSync();
  }

  String? getUiFontIdSync() {
    final value = _preferences.getString(_uiFontIdKey)?.trim();
    if (value == null || value.isEmpty) {
      return null;
    }
    return value;
  }

  Future<void> saveUiFontId(String fontId) async {
    await _preferences.setString(_uiFontIdKey, fontId.trim());
  }

  String _runtimeImageInputSupportEntryKey({
    required String providerId,
    required String modelId,
  }) {
    return '${providerId.trim()}::${modelId.trim()}';
  }

  String _modelCapabilityCacheEntryKey({
    required String providerId,
    required ApiStyle providerStyle,
    required String baseUrlFingerprint,
    required String modelId,
  }) {
    return '${providerId.trim()}::${providerStyle.name}::${baseUrlFingerprint.trim()}::${modelId.trim()}';
  }

  Future<void> selectProviderAndModel({
    required String providerId,
    required String modelId,
  }) async {
    final provider = await getProviderById(providerId);
    final model =
        provider?.models.where((item) => item.id == modelId).firstOrNull;
    if (provider != null &&
        model != null &&
        !canUseModelForChat(provider, model)) {
      throw StateError('请为对话选择支持文本回复的模型');
    }
    final current = await getSelectionState();
    await saveSelectionState(
      current.copyWith(
        selectedProviderId: providerId,
        selectedModelId: modelId,
      ),
    );
  }

  Future<String> getApiKey() async {
    final config = await getLlmConfig();
    return config.apiKey;
  }

  Future<String> getBaseUrl() async {
    final config = await getLlmConfig();
    return config.apiUrl;
  }

  Future<String> getModel() async {
    final config = await getLlmConfig();
    return config.model;
  }

  Future<SpeechInputConfig?> getSpeechInputConfig() async {
    final localDefaults = await _getLocalDefaults();
    return localDefaults?.speechInput;
  }

  Future<Map<String, dynamic>> getAdditionalConfig() async {
    final localDefaults = await _getLocalDefaults();
    final stored = _readStoredAdditionalConfig();
    return <String, dynamic>{
      ...?localDefaults?.additionalConfig,
      ...stored,
    };
  }

  Map<String, dynamic> _readStoredAdditionalConfig() {
    final raw = _preferences.getString(_additionalConfigJsonKey);
    if (raw == null || raw.trim().isEmpty) {
      return <String, dynamic>{};
    }
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) {
      return <String, dynamic>{};
    }
    return Map<String, dynamic>.from(decoded);
  }

  Future<bool> _writeStoredAdditionalConfig(Map<String, dynamic> config) {
    if (config.isEmpty) {
      return _preferences.remove(_additionalConfigJsonKey);
    }
    return _preferences.setString(
      _additionalConfigJsonKey,
      jsonEncode(config),
    );
  }

  Future<void> saveAdditionalConfigValue({
    required String key,
    required String? value,
  }) =>
      saveAdditionalConfigValues({key: value});

  /// Atomically updates or removes multiple keys inside `additionalConfig`.
  Future<void> saveAdditionalConfigValues(Map<String, String?> updates) =>
      _writes.run(() async {
        final config = _readStoredAdditionalConfig();
        for (final entry in updates.entries) {
          final trimmedKey = entry.key.trim();
          if (trimmedKey.isEmpty) continue;
          final trimmedValue = entry.value?.trim();
          if (trimmedValue == null || trimmedValue.isEmpty) {
            config.remove(trimmedKey);
          } else {
            config[trimmedKey] = trimmedValue;
          }
        }
        await _writeStoredAdditionalConfig(config);
      });

  Future<void> saveImageGenerationSelection({
    required String providerId,
    required String modelId,
  }) =>
      _writes.run(() async {
        await _writeStoredAdditionalConfig({
          ..._readStoredAdditionalConfig(),
          ..._imageSelection(providerId.trim(), modelId.trim()),
        });
      });

  Map<String, String> _imageSelection(String providerId, String modelId) => {
        'image_generation.default_provider_id': providerId,
        'image_generation.default_model_id': modelId,
      };

  Future<LLMConfig> getLlmConfig() async {
    final providers = await getProviders();
    if (providers.isEmpty) {
      throw Exception('请先在设置中新增提供方');
    }

    final selection = await getSelectionState();
    final resolvedProvider = _resolveProvider(
      providers,
      selection.selectedProviderId,
    );
    if (resolvedProvider == null) {
      throw Exception('请先在设置中新增提供方');
    }

    final resolvedModel = _resolveModel(
      resolvedProvider,
      selection.selectedModelId,
    );
    if (resolvedModel == null) {
      throw Exception('请先在设置中为当前提供方配置模型');
    }

    final additionalConfig = await getAdditionalConfig();
    final resolvedApiStyle = resolvedProvider.apiStyle ??
        const ApiProtocolResolver().resolveStyle(resolvedProvider.baseUrl);

    return LLMConfig(
      apiKey: resolvedProvider.apiKey,
      apiUrl: resolvedProvider.baseUrl,
      model: resolvedModel.id,
      apiStyle: resolvedApiStyle,
      modelSettings: resolvedModel,
      additionalConfig: {
        ...additionalConfig,
        'llm.selected_provider_id': resolvedProvider.id,
        'llm.selected_model_id': resolvedModel.id,
        'llm.selected_api_style': resolvedApiStyle.name,
        'llm.selected_base_url': resolvedProvider.baseUrl,
        'llm.selected_model_supports_image_input':
            supportsModelImageInput(resolvedProvider, resolvedModel),
        'llm.runtime_selected_model_supports_image_input':
            await getRuntimeImageInputSupport(
          providerId: resolvedProvider.id,
          modelId: resolvedModel.id,
        ),
      },
    );
  }

  Future<void> saveLlmConfig({
    required String apiKey,
    required String baseUrl,
    required String model,
  }) =>
      _writes.run(() async {
        final trimmedApiKey = apiKey.trim();
        final trimmedBaseUrl = baseUrl.trim();
        final trimmedModel = model.trim();
        final providers = [...await getProviders()];
        final selection = await getSelectionState();
        final provider = _resolveProvider(
              providers,
              selection.selectedProviderId,
            ) ??
            LlmProviderConfig(
              id: _defaultProviderId,
              name: 'Default Provider',
              apiKey: trimmedApiKey,
              baseUrl: trimmedBaseUrl,
              models: [
                LlmProviderModel(id: trimmedModel, name: trimmedModel),
              ],
            );

        final updatedModels = [...provider.models];
        if (trimmedModel.isNotEmpty &&
            updatedModels.every((item) => item.id != trimmedModel)) {
          updatedModels
              .add(LlmProviderModel(id: trimmedModel, name: trimmedModel));
        }

        final updatedProvider = LlmProviderConfig(
          id: provider.id,
          name: provider.name,
          apiKey: trimmedApiKey,
          baseUrl: trimmedBaseUrl,
          models: updatedModels,
        );

        final index =
            providers.indexWhere((item) => item.id == updatedProvider.id);
        if (index >= 0) {
          providers[index] = updatedProvider;
        } else {
          providers.add(updatedProvider);
        }

        await _writeProviders(providers);
        await saveSelectionState(
          selection.copyWith(
            selectedProviderId: updatedProvider.id,
            selectedModelId:
                trimmedModel.isEmpty ? _defaultModelName : trimmedModel,
          ),
        );

        await _preferences.remove(_legacyApiKeyKey);
        await _preferences.remove(_legacyBaseUrlKey);
        await _preferences.remove(_legacyModelKey);
      });

  Future<String?> getToolExecutionModeName() async {
    final value = _preferences.getString(_toolExecutionModeKey)?.trim();
    if (value == null || value.isEmpty) {
      return null;
    }
    return value;
  }

  Future<void> saveToolExecutionModeName(String modeName) async {
    await _preferences.setString(_toolExecutionModeKey, modeName.trim());
  }

  Future<Set<String>> getTrustedToolNames() async {
    final values = _preferences.getStringList(_trustedToolNamesKey) ?? const [];
    return values
        .map((item) => item.trim())
        .where((item) => item.isNotEmpty)
        .toSet();
  }

  Future<void> addTrustedToolName(String toolName) => _writes.run(() async {
        final trustedTools = await getTrustedToolNames();
        trustedTools.add(toolName.trim());
        await _preferences.setStringList(
          _trustedToolNamesKey,
          trustedTools.toList()..sort(),
        );
      });

  Future<void> removeTrustedToolName(String toolName) => _writes.run(() async {
        final trustedTools = await getTrustedToolNames();
        trustedTools.remove(toolName.trim());
        await _preferences.setStringList(
          _trustedToolNamesKey,
          trustedTools.toList()..sort(),
        );
      });

  Future<Set<String>> getBlockedToolNames() async {
    final values = _preferences.getStringList(_blockedToolNamesKey) ?? const [];
    return values
        .map((item) => item.trim())
        .where((item) => item.isNotEmpty)
        .toSet();
  }

  Future<void> addBlockedToolName(String toolName) => _writes.run(() async {
        final blockedTools = await getBlockedToolNames();
        blockedTools.add(toolName.trim());
        await _preferences.setStringList(
          _blockedToolNamesKey,
          blockedTools.toList()..sort(),
        );
      });

  Future<void> removeBlockedToolName(String toolName) => _writes.run(() async {
        final blockedTools = await getBlockedToolNames();
        blockedTools.remove(toolName.trim());
        await _preferences.setStringList(
          _blockedToolNamesKey,
          blockedTools.toList()..sort(),
        );
      });

  /// Returns the disabled user-installed Skill IDs.
  Future<Set<String>> getDisabledSkillIds() async {
    final values = _preferences.getStringList(_disabledSkillIdsKey) ?? const [];
    return values
        .map((item) => item.trim())
        .where((item) =>
            item.isNotEmpty && !isPreinstalledSkillId(normalizeSkillId(item)))
        .toSet();
  }

  /// Persists a user-installed Skill opt-out.
  Future<void> disableSkillId(String skillId) => _writes.run(() async {
        final id = skillId.trim();
        if (id.isEmpty || isPreinstalledSkillId(normalizeSkillId(id))) return;
        final disabled = await getDisabledSkillIds();
        disabled.add(id);
        await _preferences.setStringList(
          _disabledSkillIdsKey,
          disabled.toList()..sort(),
        );
      });

  Future<void> enableSkillId(String skillId) => _writes.run(() async {
        final disabled = await getDisabledSkillIds();
        disabled.remove(skillId.trim());
        await _preferences.setStringList(
          _disabledSkillIdsKey,
          disabled.toList()..sort(),
        );
      });

  Future<String?> getLatestSkillInstallUrl() async {
    final value = _preferences.getString(_latestSkillInstallUrlKey)?.trim();
    if (value == null || value.isEmpty) {
      return null;
    }
    return value;
  }

  Future<void> saveLatestSkillInstallUrl(String url) async {
    final trimmed = url.trim();
    if (trimmed.isEmpty) {
      await _preferences.remove(_latestSkillInstallUrlKey);
      return;
    }
    await _preferences.setString(_latestSkillInstallUrlKey, trimmed);
  }

  /// Returns the Chat Completions adapter type: `'sdk'` (default) or `'legacy'`.
  ///
  /// `legacy` 仅用于极端兼容排障，默认不应再作为日常维护或功能优化目标。
  Future<String> getChatCompletionsAdapterType() async {
    return _preferences.getString(_chatCompletionsAdapterKey) ?? 'sdk';
  }

  Future<void> setChatCompletionsAdapterType(String type) async {
    await _preferences.setString(_chatCompletionsAdapterKey, type);
  }

  /// Persists the working image selection before an edit makes it ambiguous.
  Future<void> _writeProviderEdits(
    List<LlmProviderConfig> previous,
    List<LlmProviderConfig> providers,
  ) async {
    final config = await getAdditionalConfig();
    const resolver = ImageGenerationConfigResolver();
    final current =
        resolver.resolve(providers: previous, additionalConfig: config);
    Map<String, dynamic>? previousStoredConfig;
    if (current != null &&
        resolver.resolve(providers: providers, additionalConfig: config) ==
            null) {
      final selection = _imageSelection(current.providerId, current.model);
      final stillAvailable = resolver.resolve(
        providers: providers,
        additionalConfig: {...config, ...selection},
      );
      if (stillAvailable != null) {
        previousStoredConfig = _readStoredAdditionalConfig();
        try {
          if (!await _writeStoredAdditionalConfig({
            ...previousStoredConfig,
            ...selection,
          })) {
            throw Exception('Could not save the current image model');
          }
        } catch (_) {
          await _writeStoredAdditionalConfig(previousStoredConfig);
          rethrow;
        }
      }
    }
    try {
      if (!await _writeProviders(providers)) {
        throw Exception('Could not save provider models');
      }
    } catch (_) {
      // SharedPreferences updates its local cache even if the write fails.
      final restored = await _writeProviders(previous);
      if (restored && previousStoredConfig != null) {
        await _writeStoredAdditionalConfig(previousStoredConfig);
      }
      rethrow;
    }
  }

  Future<bool> _writeProviders(List<LlmProviderConfig> providers) =>
      _preferences.setString(
        _providersJsonKey,
        jsonEncode(
            providers.map((item) => item.toJson()).toList(growable: false)),
      );

  Future<void> _writeSelection(LlmSelectionState selection) async {
    await _preferences.setString(
        _selectionJsonKey, jsonEncode(selection.toJson()));
  }

  Future<void> _backfillProviderApiStyles(
    List<LlmProviderConfig> storedProviders,
  ) async {
    final defaults = await _getLocalDefaults();
    if (defaults == null || defaults.providers.isEmpty) {
      return;
    }
    final defaultsById = {
      for (final provider in defaults.providers) provider.id: provider,
    };
    var changed = false;
    final normalizedProviders = storedProviders.map((provider) {
      if (provider.apiStyle != null) {
        return provider;
      }
      final defaultProvider = defaultsById[provider.id];
      if (defaultProvider?.apiStyle == null) {
        return provider;
      }
      changed = true;
      return LlmProviderConfig(
        id: provider.id,
        name: provider.name,
        apiKey: provider.apiKey,
        baseUrl: provider.baseUrl,
        apiStyle: defaultProvider!.apiStyle,
        models: provider.models,
      );
    }).toList(growable: false);
    if (changed) {
      await _writeProviders(normalizedProviders);
    }
  }

  Future<LlmSelectionState> _normalizeSelection(
    LlmSelectionState selection, {
    List<LlmProviderConfig>? providers,
  }) async {
    final (selectedProvider, selectedModel) =
        _resolveChatSelection(providers ?? await getProviders(), selection);
    return LlmSelectionState(
      selectedProviderId: selectedProvider?.id,
      selectedModelId: selectedModel?.id,
    );
  }

  (LlmProviderConfig?, LlmProviderModel?) _resolveChatSelection(
      List<LlmProviderConfig> providers, LlmSelectionState selection) {
    final provider = _resolveProvider(providers, selection.selectedProviderId);
    if (provider == null) return (null, null);
    final model = _resolveModel(provider, selection.selectedModelId);
    if (model != null) return (provider, model);
    for (final alternative in providers) {
      if (alternative.id == provider.id) continue;
      final replacement = _resolveModel(alternative, null);
      if (replacement != null) return (alternative, replacement);
    }
    return (provider, null);
  }

  LlmProviderConfig? _resolveProvider(
    List<LlmProviderConfig> providers,
    String? providerId, {
    String? fallbackProviderId,
  }) {
    for (final candidate in [providerId, fallbackProviderId]) {
      if (candidate == null) {
        continue;
      }
      for (final provider in providers) {
        if (provider.id == candidate) {
          return provider;
        }
      }
    }
    return providers.isEmpty ? null : providers.first;
  }

  /// Reads saved remote MCP server configurations synchronously.
  /// Stored separately from `additionalConfig` so secrets never enter LLM config.
  List<RemoteMcpServerConfig> getRemoteMcpServersSync() {
    final raw = _preferences.getString(_remoteMcpServersJsonKey);
    if (raw == null || raw.trim().isEmpty) {
      return const <RemoteMcpServerConfig>[];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const <RemoteMcpServerConfig>[];
      return decoded
          .map(RemoteMcpServerConfig.fromJson)
          .whereType<RemoteMcpServerConfig>()
          .toList(growable: false);
    } on FormatException {
      return const <RemoteMcpServerConfig>[];
    }
  }

  /// Persists remote MCP server configurations atomically.
  Future<void> saveRemoteMcpServers(List<RemoteMcpServerConfig> servers) =>
      _writes.run(() async {
        final encoded = jsonEncode(
          servers.map((server) => server.toJson()).toList(growable: false),
        );
        await _preferences.setString(_remoteMcpServersJsonKey, encoded);
      });

  LlmProviderModel? _resolveModel(
    LlmProviderConfig provider,
    String? modelId, {
    String? fallbackModelId,
  }) {
    final models =
        provider.models.where((model) => canUseModelForChat(provider, model));
    for (final candidate in [modelId, fallbackModelId]) {
      if (candidate == null) {
        continue;
      }
      for (final model in models) {
        if (model.id == candidate) {
          return model;
        }
      }
    }
    return models.firstOrNull;
  }
}
