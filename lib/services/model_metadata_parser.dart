import '../models/llm/model_capability_override.dart';
import '../models/llm/model_features.dart';

/// Reads documented model-list metadata without treating absent fields as false.
abstract final class ModelMetadataParser {
  static ModelCapabilityOverride parse(Map<String, dynamic> json) {
    int? positive(dynamic value) =>
        value is num && value > 0 ? value.toInt() : null;
    List<String>? strings(dynamic value) => value is List
        ? value.whereType<String>().toList(growable: false)
        : null;
    final capabilities = json['capabilities'];
    final caps = capabilities is Map ? capabilities : const {};
    final effort = caps['effort'] ?? json['effort'];
    final levels = effort is Map
        ? strings(effort['supported_levels']) ??
            (effort['supported'] is bool
                ? [
                    for (final level in [
                      'low',
                      'medium',
                      'high',
                      'xhigh',
                      'max'
                    ])
                      if (effort[level] is Map &&
                          effort[level]['supported'] == true)
                        level,
                  ]
                : null)
        : null;
    final imageInput = caps['image_input'];
    final thinking = caps['thinking'];
    final thinkingTypes = thinking is Map ? thinking['types'] : null;
    final input = strings(json['input_modalities']) ??
        (imageInput is Map && imageInput['supported'] is bool
            ? ['text', if (imageInput['supported'] == true) 'image']
            : null);
    final output = strings(json['output_modalities']);
    final features = ModelFeatures(
      inputModalities: input,
      outputModalities: output,
      reasoningLevels: levels,
      adaptiveThinking: thinkingTypes is Map && thinkingTypes['adaptive'] is Map
          ? thinkingTypes['adaptive']['supported'] as bool?
          : null,
    );
    return ModelCapabilityOverride(
      contextWindowTotal: positive(json['context_window']),
      maxInputTokens: positive(json['max_input_tokens'] ??
          json['input_token_limit'] ??
          json['inputTokenLimit']),
      maxOutputTokens: positive(json['max_output_tokens'] ??
          json['max_tokens'] ??
          json['outputTokenLimit']),
      features: features.toJson().isEmpty ? null : features,
    );
  }
}
