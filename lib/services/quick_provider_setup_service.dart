import 'dart:async';

import '../models/llm/api_protocol_resolver.dart';
import '../models/llm/builtin_model_catalog.dart';
import '../models/llm/llm_provider_config.dart';
import '../models/llm/llm_provider_model.dart';
import '../repositories/app_settings_repository.dart';
import 'llm_model_discovery_service.dart';
import 'llm_model_test_service.dart';
import 'models_dev_catalog.dart';

/// Supported zero-friction provider presets backed by [ModelsDevCatalog.presets].
enum QuickProviderPreset {
  openai(
    id: 'openai',
    apiKeyHint: 'sk-...',
  ),
  anthropic(
    id: 'anthropic',
    apiKeyHint: 'sk-ant-...',
  ),
  deepseek(
    id: 'deepseek',
    apiKeyHint: 'sk-...',
  ),
  openrouter(
    id: 'openrouter',
    apiKeyHint: 'sk-or-...',
  );

  const QuickProviderPreset({
    required this.id,
    required this.apiKeyHint,
  });

  /// Canonical preset ID matching [ModelsDevCatalog.presets].
  final String id;

  /// Non-sensitive placeholder prefix displayed in the key input hint.
  final String apiKeyHint;

  static const ApiProtocolResolver _protocolResolver = ApiProtocolResolver();

  /// Backing preset definition shared with provider catalog & reference metadata.
  ModelsDevProviderPreset get catalogPreset =>
      ModelsDevCatalog.presets.firstWhere((item) => item.id == id);

  /// User-facing provider name (e.g. `OpenAI`, `Anthropic`).
  String get name => catalogPreset.name;

  /// Official unnormalized base URL from [ModelsDevCatalog.presets].
  String get rawBaseUrl => catalogPreset.baseUrl;

  /// Canonical API protocol style for this preset.
  ApiStyle get apiStyle => catalogPreset.style;

  /// Normalized request endpoint URL persisted into [LlmProviderConfig.baseUrl].
  String get baseUrl =>
      _protocolResolver.buildRequestUri(rawBaseUrl, apiStyle).toString();

  /// Official API host displayed in safe UI summaries (never includes secrets).
  String get host => Uri.parse(rawBaseUrl).host;
}

/// Typed failure codes emitted by [QuickProviderSetupService].
enum QuickProviderSetupErrorCode {
  emptyApiKey,
  authFailed,
  networkFailed,
  timeout,
  noUsableModels,
  verificationFailed,
  persistenceFailed,
}

/// Safe, user-facing failure from quick provider setup.
///
/// Never echoes raw API keys or untrusted upstream error payloads.
class QuickProviderSetupException implements Exception {
  const QuickProviderSetupException({
    required this.code,
    required this.safeUserMessage,
  });

  final QuickProviderSetupErrorCode code;
  final String safeUserMessage;

  @override
  String toString() => 'QuickProviderSetupException($code: $safeUserMessage)';
}

/// Outcome returned when quick provider setup succeeds and persists state.
class QuickProviderSetupResult {
  const QuickProviderSetupResult({
    required this.preset,
    required this.provider,
    required this.selectedPrimaryModelId,
    required this.selectedSideModelId,
    required this.discoveredModelCount,
  });

  final QuickProviderPreset preset;
  final LlmProviderConfig provider;
  final String selectedPrimaryModelId;
  final String? selectedSideModelId;
  final int discoveredModelCount;
}

typedef QuickProviderDiscoverModels = Future<List<LlmProviderModel>> Function(
  LlmProviderConfig provider,
);

typedef QuickProviderVerifyModel = Future<void> Function(
  LlmProviderConfig provider,
  LlmProviderModel model,
);

/// Orchestrates one-tap provider setup: validates key, discovers models,
/// picks sensible primary + side defaults, verifies connectivity, and persists
/// without overwriting unrelated existing providers.
class QuickProviderSetupService {
  QuickProviderSetupService({
    required AppSettingsRepository repository,
    LlmModelDiscoveryService? discoveryService,
    LlmModelTestService? testService,
    QuickProviderDiscoverModels? discoverModels,
    QuickProviderVerifyModel? verifyModel,
    DateTime Function()? now,
    Duration discoveryTimeout = const Duration(seconds: 20),
    int maxCatalogPages = 5,
  })  : _repository = repository,
        _discoveryService = discoveryService ?? LlmModelDiscoveryService(),
        _testService = testService ?? LlmModelTestService(),
        _discoverModels = discoverModels,
        _verifyModel = verifyModel,
        _now = now ?? DateTime.now,
        _discoveryTimeout = discoveryTimeout,
        _maxCatalogPages = maxCatalogPages;

  final AppSettingsRepository _repository;
  final LlmModelDiscoveryService _discoveryService;
  final LlmModelTestService _testService;
  final QuickProviderDiscoverModels? _discoverModels;
  final QuickProviderVerifyModel? _verifyModel;
  final DateTime Function() _now;
  final Duration _discoveryTimeout;
  final int _maxCatalogPages;

  Future<QuickProviderSetupResult> setupWithPreset({
    required QuickProviderPreset preset,
    required String apiKey,
    String? customName,
  }) async {
    final trimmedKey = apiKey.trim();
    if (trimmedKey.isEmpty) {
      throw const QuickProviderSetupException(
        code: QuickProviderSetupErrorCode.emptyApiKey,
        safeUserMessage: '请输入 API Key 后再继续。',
      );
    }

    final displayName =
        (customName?.trim().isNotEmpty ?? false) ? customName!.trim() : preset.name;
    final probeProvider = LlmProviderConfig(
      id: 'quick-probe-${preset.id}',
      name: displayName,
      apiKey: trimmedKey,
      baseUrl: preset.baseUrl,
      apiStyle: preset.apiStyle,
      models: const [],
    );

    final discovered = await _discoverCatalogModels(probeProvider);
    final normalizedModels = _normalizeDiscoveredModels(preset, discovered);
    if (normalizedModels.isEmpty) {
      throw const QuickProviderSetupException(
        code: QuickProviderSetupErrorCode.noUsableModels,
        safeUserMessage: '未从该供应商发现可用模型，请检查密钥权限或改用完整配置。',
      );
    }

    final probeWithModels = LlmProviderConfig(
      id: probeProvider.id,
      name: displayName,
      apiKey: trimmedKey,
      baseUrl: preset.baseUrl,
      apiStyle: preset.apiStyle,
      models: normalizedModels,
    );

    final eligibleChatModels = normalizedModels
        .where((model) =>
            _repository.canUseModelForChat(probeWithModels, model) &&
            !_isObviousNonChatModelId(model.id))
        .toList(growable: false);

    if (eligibleChatModels.isEmpty) {
      throw const QuickProviderSetupException(
        code: QuickProviderSetupErrorCode.noUsableModels,
        safeUserMessage: '已连接该供应商，但未发现可用于对话的文本模型。',
      );
    }

    final primaryModel = pickPrimaryChatModel(
      preset: preset,
      eligibleChatModels: eligibleChatModels,
    );
    final sideModel = pickSideChatModel(
      preset: preset,
      eligibleChatModels: eligibleChatModels,
      primaryModel: primaryModel,
    );

    await _verifyConnectivity(probeWithModels, primaryModel);

    final orderedModels = _orderSavedModels(
      allModels: normalizedModels,
      primaryModel: primaryModel,
      sideModel: sideModel,
    );

    try {
      final existingProviders = await _repository.getProviders();
      final providerId = _allocateUniqueProviderId(
        preset: preset,
        existingIds: existingProviders.map((item) => item.id).toSet(),
      );

      final savedProvider = LlmProviderConfig(
        id: providerId,
        name: displayName,
        apiKey: trimmedKey,
        baseUrl: preset.baseUrl,
        apiStyle: preset.apiStyle,
        models: orderedModels,
        sideModelId: sideModel.id,
      );

      await _repository.saveProvider(savedProvider);
      await _repository.selectProviderAndModel(
        providerId: savedProvider.id,
        modelId: primaryModel.id,
      );

      final storedProvider =
          await _repository.getProviderById(savedProvider.id) ?? savedProvider;

      return QuickProviderSetupResult(
        preset: preset,
        provider: storedProvider,
        selectedPrimaryModelId: primaryModel.id,
        selectedSideModelId: storedProvider.sideModelId,
        discoveredModelCount: normalizedModels.length,
      );
    } on QuickProviderSetupException {
      rethrow;
    } catch (_) {
      throw const QuickProviderSetupException(
        code: QuickProviderSetupErrorCode.persistenceFailed,
        safeUserMessage: '连接已验证，但保存配置时发生错误，请重试。',
      );
    }
  }

  /// Selects the best flagship default chat model from [eligibleChatModels].
  static LlmProviderModel pickPrimaryChatModel({
    required QuickProviderPreset preset,
    required List<LlmProviderModel> eligibleChatModels,
  }) {
    assert(eligibleChatModels.isNotEmpty);

    final preferred = _primaryPreferences[preset] ?? const <String>[];
    final matched = _findBestMatchingModel(
      models: eligibleChatModels,
      patterns: preferred,
      allowLightweightVariants: false,
    );
    if (matched != null) {
      return matched;
    }

    for (final model in eligibleChatModels) {
      if (!_looksLikeLightweightSideModel(model.id)) {
        return model;
      }
    }
    return eligibleChatModels.first;
  }

  /// Selects a fast/cheap side model if available, otherwise falls back to [primaryModel].
  static LlmProviderModel pickSideChatModel({
    required QuickProviderPreset preset,
    required List<LlmProviderModel> eligibleChatModels,
    required LlmProviderModel primaryModel,
  }) {
    assert(eligibleChatModels.isNotEmpty);

    final preferred = _sidePreferences[preset] ?? const <String>[];
    final distinctModels = eligibleChatModels
        .where((model) => model.id != primaryModel.id)
        .toList(growable: false);

    // Prefer a preset-matched fast/cheap model (allowing primary itself if it
    // is already the canonical fast model, e.g. deepseek-chat).
    final distinctPreferred = _findBestMatchingModel(
      models: distinctModels,
      patterns: preferred,
      allowLightweightVariants: true,
    );
    if (distinctPreferred != null) {
      return distinctPreferred;
    }

    final anyPreferred = _findBestMatchingModel(
      models: eligibleChatModels,
      patterns: preferred,
      allowLightweightVariants: true,
    );
    if (anyPreferred != null) {
      return anyPreferred;
    }

    for (final model in distinctModels) {
      if (_looksLikeLightweightSideModel(model.id)) {
        return model;
      }
    }

    return primaryModel;
  }

  Future<List<LlmProviderModel>> _discoverCatalogModels(
    LlmProviderConfig probeProvider,
  ) async {
    final customDiscover = _discoverModels;
    if (customDiscover != null) {
      try {
        return await customDiscover(probeProvider).timeout(_discoveryTimeout);
      } on QuickProviderSetupException {
        rethrow;
      } on TimeoutException {
        throw const QuickProviderSetupException(
          code: QuickProviderSetupErrorCode.timeout,
          safeUserMessage: '获取模型列表超时，请检查网络连接后重试。',
        );
      } catch (error) {
        throw _classifyError(
          error,
          fallbackCode: QuickProviderSetupErrorCode.networkFailed,
          fallbackMessage: '无法获取可用模型列表，请检查网络连接和 API Key 后重试。',
        );
      }
    }

    final LlmModelCatalogSnapshot snapshot;
    try {
      snapshot = await _discoveryService.discoverCatalog(
        provider: probeProvider,
        timeLimit: _discoveryTimeout,
        maxPages: _maxCatalogPages,
      );
    } on TimeoutException {
      throw const QuickProviderSetupException(
        code: QuickProviderSetupErrorCode.timeout,
        safeUserMessage: '获取模型列表超时，请检查网络连接后重试。',
      );
    } catch (error) {
      throw _classifyError(
        error,
        fallbackCode: QuickProviderSetupErrorCode.networkFailed,
        fallbackMessage: '无法获取可用模型列表，请检查网络连接和 API Key 后重试。',
      );
    }

    if (snapshot.models.isNotEmpty &&
        (snapshot.stopReason == LlmModelCatalogStopReason.complete ||
            snapshot.stopReason == LlmModelCatalogStopReason.pageLimit)) {
      return snapshot.models;
    }

    switch (snapshot.stopReason) {
      case LlmModelCatalogStopReason.accessDenied:
        throw const QuickProviderSetupException(
          code: QuickProviderSetupErrorCode.authFailed,
          safeUserMessage: 'API Key 验证失败（HTTP 401/403），请确认密钥有效且具有访问权限。',
        );
      case LlmModelCatalogStopReason.deadline:
        if (snapshot.models.isNotEmpty) {
          return snapshot.models;
        }
        throw const QuickProviderSetupException(
          code: QuickProviderSetupErrorCode.timeout,
          safeUserMessage: '获取模型列表超时，请检查网络连接后重试。',
        );
      case LlmModelCatalogStopReason.complete:
      case LlmModelCatalogStopReason.pageLimit:
        return snapshot.models;
      case LlmModelCatalogStopReason.requestFailed:
      case LlmModelCatalogStopReason.invalidResponse:
      case LlmModelCatalogStopReason.invalidPagination:
        if (snapshot.models.isNotEmpty) {
          return snapshot.models;
        }
        throw const QuickProviderSetupException(
          code: QuickProviderSetupErrorCode.networkFailed,
          safeUserMessage: '无法获取可用模型列表，请检查网络连接或该供应商服务状态后重试。',
        );
    }
  }

  Future<void> _verifyConnectivity(
    LlmProviderConfig provider,
    LlmProviderModel primaryModel,
  ) async {
    try {
      final verifier = _verifyModel;
      if (verifier != null) {
        await verifier(provider, primaryModel).timeout(_discoveryTimeout);
      } else {
        await _testService
            .testModel(provider: provider, model: primaryModel)
            .timeout(_discoveryTimeout);
      }
    } on QuickProviderSetupException {
      rethrow;
    } on TimeoutException {
      throw const QuickProviderSetupException(
        code: QuickProviderSetupErrorCode.timeout,
        safeUserMessage: '验证模型连接超时，请检查网络连接后重试。',
      );
    } catch (error) {
      throw _classifyError(
        error,
        fallbackCode: QuickProviderSetupErrorCode.verificationFailed,
        fallbackMessage: '模型连通性验证失败，请检查密钥权限、账户余额或网络连接后重试。',
      );
    }
  }

  QuickProviderSetupException _classifyError(
    Object error, {
    required QuickProviderSetupErrorCode fallbackCode,
    required String fallbackMessage,
  }) {
    if (error is QuickProviderSetupException) {
      return error;
    }
    final normalized = error.toString().toLowerCase();
    final isAuthError = normalized.contains('401') ||
        normalized.contains('403') ||
        normalized.contains('unauthorized') ||
        normalized.contains('forbidden') ||
        normalized.contains('invalid_api_key') ||
        normalized.contains('authentication');
    if (isAuthError) {
      return const QuickProviderSetupException(
        code: QuickProviderSetupErrorCode.authFailed,
        safeUserMessage: 'API Key 验证失败（HTTP 401/403），请确认密钥有效且具有访问权限。',
      );
    }
    final isTimeout = normalized.contains('timed out') ||
        normalized.contains('timeout');
    if (isTimeout) {
      return const QuickProviderSetupException(
        code: QuickProviderSetupErrorCode.timeout,
        safeUserMessage: '请求超时，请检查网络连接后重试。',
      );
    }
    return QuickProviderSetupException(
      code: fallbackCode,
      safeUserMessage: fallbackMessage,
    );
  }

  List<LlmProviderModel> _normalizeDiscoveredModels(
    QuickProviderPreset preset,
    List<LlmProviderModel> rawModels,
  ) {
    final seen = <String>{};
    final result = <LlmProviderModel>[];
    for (final raw in rawModels) {
      final id = raw.id.trim();
      if (id.isEmpty || !seen.add(id)) {
        continue;
      }
      final supportsImageGeneration = raw.supportsImageGeneration ||
          BuiltinModelCatalog.lookup(id)?.features.image?.generation == true;
      final normalized = LlmProviderModel(
        id: id,
        name: raw.name.trim(),
        supportsImageInput: raw.supportsImageInput,
        supportsImageGeneration: supportsImageGeneration,
        capabilityOverride: raw.capabilityOverride,
        discoveredMetadata: raw.discoveredMetadata,
        referenceMetadata: raw.referenceMetadata,
        reasoningEffort: raw.reasoningEffort,
        imagePreferences: raw.imagePreferences,
      );
      result.add(
        _repository.modelsDevCatalog.annotate(
          preset.baseUrl,
          preset.apiStyle,
          normalized,
        ),
      );
    }
    return result;
  }

  List<LlmProviderModel> _orderSavedModels({
    required List<LlmProviderModel> allModels,
    required LlmProviderModel primaryModel,
    required LlmProviderModel sideModel,
  }) {
    final ordered = <LlmProviderModel>[primaryModel];
    if (sideModel.id != primaryModel.id) {
      ordered.add(sideModel);
    }
    for (final model in allModels) {
      if (model.id == primaryModel.id || model.id == sideModel.id) {
        continue;
      }
      ordered.add(model);
    }
    return ordered;
  }

  String _allocateUniqueProviderId({
    required QuickProviderPreset preset,
    required Set<String> existingIds,
  }) {
    final baseId = 'quick-${preset.id}-${_now().millisecondsSinceEpoch}';
    if (!existingIds.contains(baseId)) {
      return baseId;
    }
    var suffix = 2;
    while (existingIds.contains('$baseId-$suffix')) {
      suffix++;
    }
    return '$baseId-$suffix';
  }

  static const Map<QuickProviderPreset, List<String>> _primaryPreferences = {
    QuickProviderPreset.openai: [
      'gpt-5.4',
      'gpt-5.3',
      'gpt-5.2',
      'gpt-5.1',
      'gpt-5',
      'gpt-4.1',
      'gpt-4o',
      'gpt-6-luna',
      'o4-mini',
      'o3',
    ],
    QuickProviderPreset.anthropic: [
      'claude-sonnet-4-6',
      'claude-sonnet-4-5',
      'claude-sonnet-4',
      'claude-opus-4-7',
      'claude-opus-4-6',
      'claude-opus-4-5',
      'claude-3-7-sonnet',
      'claude-3-5-sonnet',
      'claude-haiku-4-5',
    ],
    QuickProviderPreset.deepseek: [
      'deepseek-v4-pro',
      'deepseek-chat',
      'deepseek-v4-flash',
      'deepseek-flash',
      'deepseek-reasoner',
    ],
    QuickProviderPreset.openrouter: [
      'anthropic/claude-sonnet-4.6',
      'anthropic/claude-sonnet-4-6',
      'anthropic/claude-sonnet-4.5',
      'anthropic/claude-sonnet-4',
      'openai/gpt-5.4',
      'openai/gpt-5',
      'openai/gpt-4.1',
      'openai/gpt-4o',
      'google/gemini-2.5-pro',
      'google/gemini-3-pro',
      'deepseek/deepseek-v4-pro',
      'deepseek/deepseek-chat',
    ],
  };

  static const Map<QuickProviderPreset, List<String>> _sidePreferences = {
    QuickProviderPreset.openai: [
      'gpt-5.4-mini',
      'gpt-5.4-nano',
      'gpt-5-mini',
      'gpt-5-nano',
      'gpt-4.1-mini',
      'gpt-4.1-nano',
      'gpt-4o-mini',
    ],
    QuickProviderPreset.anthropic: [
      'claude-haiku-4-5',
      'claude-3-5-haiku',
      'claude-3-haiku',
    ],
    QuickProviderPreset.deepseek: [
      'deepseek-flash',
      'deepseek-v4-flash',
      'deepseek-chat',
    ],
    QuickProviderPreset.openrouter: [
      'anthropic/claude-haiku-4.5',
      'anthropic/claude-haiku-4-5',
      'anthropic/claude-3.5-haiku',
      'openai/gpt-5.4-mini',
      'openai/gpt-5-mini',
      'openai/gpt-4.1-mini',
      'openai/gpt-4o-mini',
      'google/gemini-2.5-flash',
      'google/gemini-2.0-flash',
      'google/gemini-3-flash',
      'deepseek/deepseek-flash',
      'deepseek/deepseek-chat',
    ],
  };

  static const List<String> _nonFlagshipVariantTokens = [
    'mini',
    'nano',
    'lite',
    'micro',
    'audio',
    'realtime',
    'transcribe',
    'tts',
    'search',
    'image',
    'codex',
    'batch',
    'instruct',
  ];

  static const List<String> _nonChatVariantTokens = [
    'audio',
    'realtime',
    'transcribe',
    'tts',
    'search',
    'image',
    'batch',
  ];

  static LlmProviderModel? _findBestMatchingModel({
    required List<LlmProviderModel> models,
    required List<String> patterns,
    required bool allowLightweightVariants,
  }) {
    if (models.isEmpty || patterns.isEmpty) {
      return null;
    }

    for (final pattern in patterns) {
      final lowerPattern = pattern.toLowerCase();
      LlmProviderModel? prefixMatch;
      for (final model in models) {
        final lowerId = model.id.toLowerCase().trim();
        if (lowerId == lowerPattern) {
          return model;
        }
        if (prefixMatch == null &&
            _matchesPrefixVariant(
              lowerId: lowerId,
              lowerPattern: lowerPattern,
              allowLightweightVariants: allowLightweightVariants,
            )) {
          prefixMatch = model;
        }
      }
      if (prefixMatch != null) {
        return prefixMatch;
      }
    }
    return null;
  }

  static bool _matchesPrefixVariant({
    required String lowerId,
    required String lowerPattern,
    required bool allowLightweightVariants,
  }) {
    if (!lowerId.startsWith('$lowerPattern-') &&
        !lowerId.startsWith('$lowerPattern:')) {
      return false;
    }
    final suffix = lowerId.substring(lowerPattern.length + 1);
    final blockedTokens = allowLightweightVariants
        ? _nonChatVariantTokens
        : _nonFlagshipVariantTokens;
    for (final token in blockedTokens) {
      if (_containsWordToken(suffix, token)) {
        return false;
      }
    }
    return true;
  }

  static bool _isObviousNonChatModelId(String modelId) {
    final lower = modelId.toLowerCase().trim();
    const nonChatTokens = [
      'embedding',
      'whisper',
      'tts',
      'dall-e',
      'moderation',
      'sora',
      'babbage',
      'davinci',
      'rerank',
      'transcribe',
      'realtime',
      'imagen',
      'stable-diffusion',
      'flux',
    ];
    for (final token in nonChatTokens) {
      if (_containsWordToken(lower, token)) {
        return true;
      }
    }
    return false;
  }

  static bool _looksLikeLightweightSideModel(String modelId) {
    final lower = modelId.toLowerCase().trim();
    const lightweightTokens = [
      'mini',
      'nano',
      'haiku',
      'flash',
      'lite',
      'small',
      'fast',
    ];
    for (final token in lightweightTokens) {
      if (_containsWordToken(lower, token)) {
        return true;
      }
    }
    return false;
  }

  static bool _containsWordToken(String value, String token) {
    final escaped = RegExp.escape(token);
    return RegExp('(^|[^a-z0-9])$escaped([^a-z0-9]|\$)').hasMatch(value);
  }
}
