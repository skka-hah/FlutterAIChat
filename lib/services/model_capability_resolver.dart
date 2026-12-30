import 'dart:async';

import '../models/llm/api_protocol_resolver.dart';
import '../models/llm/llm_config.dart';
import '../models/llm/model_capability_source_kind.dart';
import '../models/llm/model_capability_override.dart';
import 'model_profile_resolver.dart';
import '../models/llm/resolved_model_budget.dart';
import '../models/llm/resolved_model_capability.dart';
import '../repositories/app_settings_repository.dart';
import 'model_capability_sources/provider_model_capability_source.dart';
import 'model_budget_registry.dart';

/// Resolves runtime capability facts before budget policy is applied.
class ModelCapabilityResolver {
  ModelCapabilityResolver({
    required AppSettingsRepository settingsRepository,
    required ModelBudgetRegistry budgetRegistry,
    this.providerSources = const [],
    this.catalogSource,
  })  : _settingsRepository = settingsRepository,
        _budgetRegistry = budgetRegistry;

  final AppSettingsRepository _settingsRepository;
  final ModelBudgetRegistry _budgetRegistry;
  final List<ProviderModelCapabilitySource> providerSources;
  final ModelCapabilitySource? catalogSource;

  final Map<String, Future<void>> _refreshes = {};
  final Map<String, DateTime> _refreshedAt = {};

  ResolvedModelBudget resolveCachedOrFallback(LLMConfig config) {
    unawaited(refreshInBackground(config));
    return readCachedOrFallback(config);
  }

  /// Resolves the budget from local facts without scheduling a refresh.
  ResolvedModelBudget readCachedOrFallback(LLMConfig config) {
    final cached = _resolveCachedCapability(config);
    final provider = cached?.source == ModelCapabilitySourceKind.catalog &&
            catalogSource == null
        ? null
        : cached;
    return _resolve(config,
        provider: provider, local: _resolveLocalOverrideCapability(config));
  }

  Future<ResolvedModelBudget> resolveForRuntime(LLMConfig config) async {
    final local = await _resolveLocalOverrideCapabilityAsync(config);
    final provider = await _resolveProviderCapability(config);
    final catalog = provider == null && catalogSource != null
        ? await _resolveCatalogCapability(config)
        : null;
    final metadata = provider ?? catalog;
    if (metadata != null) {
      await _settingsRepository.saveModelCapabilityCache(metadata);
    }
    return _resolve(config, provider: metadata, local: local);
  }

  ResolvedModelBudget _resolve(
    LLMConfig config, {
    ResolvedModelCapability? provider,
    ResolvedModelCapability? local,
  }) {
    final fallback = _budgetRegistry.resolveFallbackCapability(config.model);
    final target = _readCapabilityTarget(config);
    final localOverride = config.modelSettings?.capabilityOverride ??
        (local == null
            ? null
            : ModelCapabilityOverride(
                contextWindowTotal: local.contextWindowTotal,
                maxInputTokens: local.maxInputTokens,
                maxOutputTokens: local.maxOutputTokens,
              ));
    final capability = ModelProfileResolver.resolve(
      providerId: target?.providerId ?? 'unknown-provider',
      baseUrl: target?.baseUrlFingerprint ?? config.apiUrl,
      style:
          target?.providerStyle ?? config.apiStyle ?? ApiStyle.chatCompletions,
      modelId: config.model,
      model: config.modelSettings,
      provider: provider,
      fallback: fallback,
      override: localOverride,
    );
    return ResolvedModelBudget(
      capability: capability,
      policy: _budgetRegistry.resolvePolicy(config.model),
    );
  }

  Future<void> refreshInBackground(LLMConfig config) {
    final key = '${config.apiUrl}|${config.apiStyle?.name}|${config.model}';
    final active = _refreshes[key];
    if (active != null) return active;
    final last = _refreshedAt[key];
    if (last != null &&
        DateTime.now().difference(last) < const Duration(minutes: 5)) {
      return Future<void>.value();
    }
    final refresh = () async {
      try {
        await resolveForRuntime(config);
        _refreshedAt[key] = DateTime.now();
      } catch (_) {
        // A failed refresh must leave the last cached facts usable.
      }
    }();
    _refreshes[key] = refresh;
    return refresh.whenComplete(() => _refreshes.remove(key));
  }

  ResolvedModelCapability? _resolveLocalOverrideCapability(LLMConfig config) {
    final providerId =
        (config.additionalConfig['llm.selected_provider_id'] as String?)
            ?.trim();
    final baseUrl =
        (config.additionalConfig['llm.selected_base_url'] as String?)?.trim();
    final rawStyle =
        (config.additionalConfig['llm.selected_api_style'] as String?)?.trim();
    if (providerId == null ||
        providerId.isEmpty ||
        baseUrl == null ||
        baseUrl.isEmpty) {
      return null;
    }
    final override = config.modelSettings?.capabilityOverride ??
        (config.modelSettings == null
            ? _settingsRepository.getSelectedModelCapabilityOverrideSync()
            : null);
    if (override == null || override.isEmpty) {
      return null;
    }
    return ResolvedModelCapability(
      providerId: providerId,
      providerStyle: _readApiStyle(rawStyle) ??
          config.apiStyle ??
          ApiStyle.chatCompletions,
      baseUrlFingerprint: baseUrl,
      modelId: config.model.trim(),
      contextWindowTotal: override.contextWindowTotal,
      maxInputTokens: override.maxInputTokens,
      maxOutputTokens: override.maxOutputTokens,
      source: ModelCapabilitySourceKind.localOverride,
    );
  }

  Future<ResolvedModelCapability?> _resolveLocalOverrideCapabilityAsync(
    LLMConfig config,
  ) async {
    final providerId =
        (config.additionalConfig['llm.selected_provider_id'] as String?)
            ?.trim();
    final baseUrl =
        (config.additionalConfig['llm.selected_base_url'] as String?)?.trim();
    final rawStyle =
        (config.additionalConfig['llm.selected_api_style'] as String?)?.trim();
    if (providerId == null ||
        providerId.isEmpty ||
        baseUrl == null ||
        baseUrl.isEmpty) {
      return null;
    }
    final override = config.modelSettings?.capabilityOverride ??
        (config.modelSettings == null
            ? await _settingsRepository.getSelectedModelCapabilityOverride()
            : null);
    if (override == null || override.isEmpty) {
      return null;
    }
    return ResolvedModelCapability(
      providerId: providerId,
      providerStyle: _readApiStyle(rawStyle) ??
          config.apiStyle ??
          ApiStyle.chatCompletions,
      baseUrlFingerprint: baseUrl,
      modelId: config.model.trim(),
      contextWindowTotal: override.contextWindowTotal,
      maxInputTokens: override.maxInputTokens,
      maxOutputTokens: override.maxOutputTokens,
      source: ModelCapabilitySourceKind.localOverride,
    );
  }

  ResolvedModelCapability? _resolveCachedCapability(LLMConfig config) {
    final target = _readCapabilityTarget(config);
    if (target == null) {
      return null;
    }
    return _settingsRepository.getModelCapabilityCacheSync(
      providerId: target.providerId,
      providerStyle: target.providerStyle,
      baseUrlFingerprint: target.baseUrlFingerprint,
      modelId: target.modelId,
    );
  }

  Future<ResolvedModelCapability?> _resolveProviderCapability(
    LLMConfig config,
  ) async {
    for (final source in providerSources) {
      if (!source.supports(config)) {
        continue;
      }
      try {
        final capability = await source.fetch(config).timeout(
              const Duration(seconds: 10),
            );
        if (capability != null) {
          return capability;
        }
      } catch (_) {
        continue;
      }
    }
    return null;
  }

  Future<ResolvedModelCapability?> _resolveCatalogCapability(
    LLMConfig config,
  ) async {
    final source = catalogSource;
    if (source == null) {
      return null;
    }
    try {
      return await source.fetch(config);
    } catch (_) {
      return null;
    }
  }

  _CapabilityTarget? _readCapabilityTarget(LLMConfig config) {
    final providerId =
        (config.additionalConfig['llm.selected_provider_id'] as String?)
            ?.trim();
    final baseUrl =
        (config.additionalConfig['llm.selected_base_url'] as String?)?.trim();
    final modelId = config.model.trim();
    if (providerId == null ||
        providerId.isEmpty ||
        baseUrl == null ||
        baseUrl.isEmpty ||
        modelId.isEmpty) {
      return null;
    }
    final rawStyle =
        (config.additionalConfig['llm.selected_api_style'] as String?)?.trim();
    return _CapabilityTarget(
      providerId: providerId,
      providerStyle: _readApiStyle(rawStyle) ??
          config.apiStyle ??
          ApiStyle.chatCompletions,
      baseUrlFingerprint: baseUrl,
      modelId: modelId,
    );
  }

  ApiStyle? _readApiStyle(String? rawValue) {
    if (rawValue == null || rawValue.isEmpty) {
      return null;
    }
    for (final style in ApiStyle.values) {
      if (style.name == rawValue) {
        return style;
      }
    }
    return null;
  }
}

class _CapabilityTarget {
  const _CapabilityTarget({
    required this.providerId,
    required this.providerStyle,
    required this.baseUrlFingerprint,
    required this.modelId,
  });

  final String providerId;
  final ApiStyle providerStyle;
  final String baseUrlFingerprint;
  final String modelId;
}
