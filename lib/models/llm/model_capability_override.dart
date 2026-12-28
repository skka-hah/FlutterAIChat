import 'model_features.dart';

/// Optional locally-declared capability limits attached to one provider model.
class ModelCapabilityOverride {
  final int? contextWindowTotal;
  final int? maxInputTokens;
  final int? maxOutputTokens;

  final ModelFeatures? features;

  const ModelCapabilityOverride({
    this.contextWindowTotal,
    this.maxInputTokens,
    this.maxOutputTokens,
    this.features,
  });

  factory ModelCapabilityOverride.fromJson(Map<String, dynamic> json) {
    return ModelCapabilityOverride(
      contextWindowTotal: _readInt(
        json['contextWindowTotal'] ?? json['context_window_total'],
      ),
      maxInputTokens: _readInt(
        json['maxInputTokens'] ?? json['max_input_tokens'],
      ),
      maxOutputTokens: _readInt(
        json['maxOutputTokens'] ?? json['max_output_tokens'],
      ),
      features: json['features'] is Map
          ? ModelFeatures.fromJson(
              Map<String, dynamic>.from(json['features'] as Map))
          : null,
    );
  }

  bool get isEmpty =>
      contextWindowTotal == null &&
      maxInputTokens == null &&
      maxOutputTokens == null &&
      (features == null || features!.toJson().isEmpty);

  Map<String, dynamic> toJson() {
    return {
      if (contextWindowTotal != null) 'contextWindowTotal': contextWindowTotal,
      if (maxInputTokens != null) 'maxInputTokens': maxInputTokens,
      if (maxOutputTokens != null) 'maxOutputTokens': maxOutputTokens,
      if (features != null) 'features': features!.toJson(),
    };
  }

  static int? _readInt(dynamic value) {
    if (value is int && value > 0) {
      return value;
    }
    if (value is num && value > 0) {
      return value.toInt();
    }
    return null;
  }
}
