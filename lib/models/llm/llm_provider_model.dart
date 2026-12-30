import 'model_capability_override.dart';
import 'image_generation_preferences.dart';
import 'builtin_model_catalog.dart';

class LlmProviderModel {
  /// Stable model identifier sent directly to the upstream API.
  final String id;

  /// Optional user-facing label shown in settings and model management UI.
  /// When empty, the UI should fall back to the model id.
  final String name;

  /// Whether this concrete model entry is known to support image input.
  final bool supportsImageInput;

  /// Whether this concrete model entry is known to support image generation.
  final bool supportsImageGeneration;

  /// Optional local capability limits attached to this concrete model entry.
  final ModelCapabilityOverride? capabilityOverride;

  /// Metadata returned by the configured service during discovery.
  final ModelCapabilityOverride? discoveredMetadata;

  /// Ephemeral reference facts for this connection, never persisted as
  /// provider-discovered metadata.
  final ModelCapabilityOverride? referenceMetadata;

  /// Null leaves reasoning to the provider default.
  final String? reasoningEffort;

  final ImageGenerationPreferences? imagePreferences;

  const LlmProviderModel({
    required this.id,
    required this.name,
    this.supportsImageInput = false,
    this.supportsImageGeneration = false,
    this.capabilityOverride,
    this.discoveredMetadata,
    this.referenceMetadata,
    this.reasoningEffort,
    this.imagePreferences,
  });

  /// Adds reference facts without changing the saved model configuration.
  LlmProviderModel withReferenceMetadata(ModelCapabilityOverride? metadata) =>
      LlmProviderModel(
        id: id,
        name: name,
        supportsImageInput: supportsImageInput,
        supportsImageGeneration: supportsImageGeneration,
        capabilityOverride: capabilityOverride,
        discoveredMetadata: discoveredMetadata,
        referenceMetadata: metadata,
        reasoningEffort: reasoningEffort,
        imagePreferences: imagePreferences,
      );

  factory LlmProviderModel.fromJson(Map<String, dynamic> json) {
    final capabilityOverride = ModelCapabilityOverride.fromJson(json);
    final id = (json['id'] as String? ?? '').trim();
    final imageGeneration =
        json['supportsImageGeneration'] ?? json['supports_image_generation'];
    return LlmProviderModel(
      id: id,
      name: (json['name'] as String? ?? '').trim(),
      supportsImageInput: json['supportsImageInput'] == true ||
          json['supports_image_input'] == true,
      supportsImageGeneration: imageGeneration is bool
          ? imageGeneration
          : BuiltinModelCatalog.lookup(id)?.features.image?.generation == true,
      capabilityOverride:
          capabilityOverride.isEmpty ? null : capabilityOverride,
      discoveredMetadata: json['discoveredMetadata'] is Map
          ? ModelCapabilityOverride.fromJson(
              Map<String, dynamic>.from(json['discoveredMetadata'] as Map))
          : null,
      reasoningEffort: json['reasoningEffort'] as String?,
      imagePreferences: json['imagePreferences'] is Map
          ? ImageGenerationPreferences.fromJson(
              Map<String, dynamic>.from(json['imagePreferences'] as Map))
          : null,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'supportsImageInput': supportsImageInput,
      'supportsImageGeneration': supportsImageGeneration,
      ...?capabilityOverride?.toJson(),
      if (discoveredMetadata != null)
        'discoveredMetadata': discoveredMetadata!.toJson(),
      if (reasoningEffort != null) 'reasoningEffort': reasoningEffort,
      if (imagePreferences != null)
        'imagePreferences': imagePreferences!.toJson(),
    };
  }

  /// Effective label used by UI when a custom name is absent.
  String get displayName => name.isEmpty ? id : name;
}
