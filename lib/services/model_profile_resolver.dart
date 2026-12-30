import '../models/llm/api_protocol_resolver.dart';
import '../models/llm/builtin_model_catalog.dart';
import '../models/llm/llm_provider_model.dart';
import '../models/llm/model_capability_override.dart';
import '../models/llm/model_capability_source_kind.dart';
import '../models/llm/model_features.dart';
import '../models/llm/resolved_model_capability.dart';

/// Merges facts field by field. User settings always take precedence.
abstract final class ModelProfileResolver {
  /// Dedicated image generators cannot answer chat or text side requests.
  /// An explicit text output declaration also allows multimodal generators.
  static bool canUseForChat(LlmProviderModel model,
      {ResolvedModelCapability? providerMetadata}) {
    final features = resolve(
      providerId: providerMetadata?.providerId ?? '',
      baseUrl: providerMetadata?.baseUrlFingerprint ?? '',
      style: providerMetadata?.providerStyle ?? ApiStyle.chatCompletions,
      modelId: model.id,
      model: model,
      provider: providerMetadata,
    ).features;
    return allowsChatOutput(model.id, features,
        imageGenerationConfigured: model.supportsImageGeneration);
  }

  /// Uses documented model purpose and resolved output facts for chat eligibility.
  static bool allowsChatOutput(String modelId, ModelFeatures features,
      {required bool imageGenerationConfigured}) {
    if (BuiltinModelCatalog.lookup(modelId)?.dedicatedImageGeneration == true) {
      return false;
    }
    final output = features.outputModalities;
    if (output != null && output.isNotEmpty) return output.contains('text');
    return features.image?.generation != true && !imageGenerationConfigured;
  }

  /// Returns null when image input has not been established.
  static bool? supportsImageInput(LlmProviderModel model) {
    final modalities = resolve(
      providerId: '',
      baseUrl: '',
      style: ApiStyle.chatCompletions,
      modelId: model.id,
      model: model,
    ).features.inputModalities;
    return modalities?.contains('image') ??
        (model.supportsImageInput ? true : null);
  }

  static ResolvedModelCapability resolve({
    required String providerId,
    required String baseUrl,
    required ApiStyle style,
    required String modelId,
    LlmProviderModel? model,
    ResolvedModelCapability? provider,
    ResolvedModelCapability? fallback,
    ModelCapabilityOverride? override,
  }) {
    final builtin = BuiltinModelCatalog.lookup(modelId);
    final values = <String, dynamic>{};
    final sources = <String, ModelCapabilitySourceKind>{};

    void add(Map<String, dynamic> data, ModelCapabilitySourceKind source) {
      for (final entry in data.entries) {
        if (entry.key == 'features' && entry.value is Map) {
          for (final feature in (entry.value as Map).entries) {
            if (feature.key == 'image' && feature.value is Map) {
              for (final image in (feature.value as Map).entries) {
                final key = 'image.${image.key}';
                values[key] = image.value;
                sources[key] = source;
              }
            } else {
              values[feature.key.toString()] = feature.value;
              sources[feature.key.toString()] = source;
            }
          }
        } else {
          values[entry.key] = entry.value;
          sources[entry.key] = source;
        }
      }
    }

    if (fallback != null) {
      add({
        if (fallback.contextWindowTotal != null)
          'contextWindowTotal': fallback.contextWindowTotal,
        if (fallback.maxInputTokens != null)
          'maxInputTokens': fallback.maxInputTokens,
        if (fallback.maxOutputTokens != null)
          'maxOutputTokens': fallback.maxOutputTokens,
      }, ModelCapabilitySourceKind.builtInFallback);
    }
    if (model?.referenceMetadata != null) {
      add(model!.referenceMetadata!.toJson(),
          ModelCapabilitySourceKind.modelsDev);
    }
    if (builtin != null) {
      add({...builtin.limits.toJson(), 'features': builtin.features.toJson()},
          ModelCapabilitySourceKind.builtinCatalog);
    }
    if (model?.discoveredMetadata != null) {
      add(model!.discoveredMetadata!.toJson(),
          ModelCapabilitySourceKind.providerMetadata);
    }
    if (provider != null) {
      final data = {
        if (provider.contextWindowTotal != null)
          'contextWindowTotal': provider.contextWindowTotal,
        if (provider.maxInputTokens != null)
          'maxInputTokens': provider.maxInputTokens,
        if (provider.maxOutputTokens != null)
          'maxOutputTokens': provider.maxOutputTokens,
        'features': provider.features.toJson(),
      };
      add(data, provider.source);
      for (final entry in provider.fieldSources.entries) {
        sources[entry.key] = entry.value;
      }
    }
    final local = override ?? model?.capabilityOverride;
    if (local != null) {
      add(local.toJson(), ModelCapabilitySourceKind.localOverride);
    }
    // An input limit alone does not establish a combined context window.
    if (sources['contextWindowTotal'] ==
            ModelCapabilitySourceKind.builtInFallback &&
        sources['maxInputTokens'] != null &&
        sources['maxInputTokens'] !=
            ModelCapabilitySourceKind.builtInFallback) {
      values.remove('contextWindowTotal');
      sources.remove('contextWindowTotal');
    }

    final image = <String, dynamic>{};
    final features = <String, dynamic>{};
    for (final entry in values.entries) {
      if (entry.key.startsWith('image.')) {
        image[entry.key.substring(6)] = entry.value;
      } else if (!const {
        'contextWindowTotal',
        'maxInputTokens',
        'maxOutputTokens'
      }.contains(entry.key)) {
        features[entry.key] = entry.value;
      }
    }
    if (image.isNotEmpty) features['image'] = image;
    final source = sources['contextWindowTotal'] ??
        sources['maxOutputTokens'] ??
        sources['maxInputTokens'] ??
        ModelCapabilitySourceKind.builtInFallback;
    return ResolvedModelCapability(
      providerId: providerId,
      providerStyle: style,
      baseUrlFingerprint: baseUrl,
      modelId: modelId,
      contextWindowTotal: values['contextWindowTotal'] as int?,
      maxInputTokens: values['maxInputTokens'] as int?,
      maxOutputTokens: values['maxOutputTokens'] as int?,
      features: ModelFeatures.fromJson(features),
      source: source,
      fieldSources: sources,
    );
  }
}
