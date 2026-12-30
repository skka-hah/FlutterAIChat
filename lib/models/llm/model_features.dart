/// Capabilities declared for a particular model and service. Null means unknown.
class ModelFeatures {
  /// Standard choices offered when a provider has not published its levels.
  static const standardReasoningLevels = [
    'none',
    'minimal',
    'low',
    'medium',
    'high',
    'xhigh',
    'max',
  ];
  const ModelFeatures({
    this.inputModalities,
    this.outputModalities,
    this.tools,
    this.structuredOutput,
    this.parallelTools,
    this.reasoningLevels,
    this.canDisableThinking,
    this.chatThinkingToggle,
    this.adaptiveThinking,
    this.temperature,
    this.topP,
    this.image,
  });

  final List<String>? inputModalities;
  final List<String>? outputModalities;
  final bool? tools;

  /// Whether the model declares support for structured output.
  final bool? structuredOutput;
  final bool? parallelTools;

  /// Native effort values accepted by the model, excluding the automatic setting.
  final List<String>? reasoningLevels;
  final bool? canDisableThinking;

  /// Chat Completions uses a native thinking object to disable reasoning.
  final bool? chatThinkingToggle;
  final bool? adaptiveThinking;
  final bool? temperature;
  final bool? topP;
  final ImageModelFeatures? image;

  /// Null means the service has not declared its supported effort levels.
  List<String>? get availableReasoningLevels {
    if (reasoningLevels == null && canDisableThinking != true) return null;
    return [
      if (canDisableThinking == true) 'none',
      ...?reasoningLevels
          ?.where((level) => level != 'none' || canDisableThinking != true),
    ];
  }

  factory ModelFeatures.fromJson(Map<String, dynamic> json) => ModelFeatures(
        inputModalities: _strings(json['inputModalities']),
        outputModalities: _strings(json['outputModalities']),
        tools: json['tools'] as bool?,
        structuredOutput: json['structuredOutput'] as bool?,
        parallelTools: json['parallelTools'] as bool?,
        reasoningLevels: _strings(json['reasoningLevels']),
        canDisableThinking: json['canDisableThinking'] as bool?,
        chatThinkingToggle: json['chatThinkingToggle'] as bool?,
        adaptiveThinking: json['adaptiveThinking'] as bool?,
        temperature: json['temperature'] as bool?,
        topP: json['topP'] as bool?,
        image: json['image'] is Map
            ? ImageModelFeatures.fromJson(
                Map<String, dynamic>.from(json['image'] as Map))
            : null,
      );

  Map<String, dynamic> toJson() => {
        if (inputModalities != null) 'inputModalities': inputModalities,
        if (outputModalities != null) 'outputModalities': outputModalities,
        if (tools != null) 'tools': tools,
        if (structuredOutput != null) 'structuredOutput': structuredOutput,
        if (parallelTools != null) 'parallelTools': parallelTools,
        if (reasoningLevels != null) 'reasoningLevels': reasoningLevels,
        if (canDisableThinking != null)
          'canDisableThinking': canDisableThinking,
        if (chatThinkingToggle != null)
          'chatThinkingToggle': chatThinkingToggle,
        if (adaptiveThinking != null) 'adaptiveThinking': adaptiveThinking,
        if (temperature != null) 'temperature': temperature,
        if (topP != null) 'topP': topP,
        if (image != null) 'image': image!.toJson(),
      };

  static List<String>? _strings(dynamic value) =>
      value is List ? value.whereType<String>().toList(growable: false) : null;
}

/// Image capabilities describe the upstream; the active adapter may support a subset.
class ImageModelFeatures {
  const ImageModelFeatures({
    this.generation,
    this.editing,
    this.referenceImages,
    this.sizes,
    this.flexibleSizes,
    this.qualities,
    this.formats,
    this.backgrounds,
  });

  final bool? generation;
  final bool? editing;
  final int? referenceImages;
  final List<String>? sizes;
  final bool? flexibleSizes;
  final List<String>? qualities;
  final List<String>? formats;
  final List<String>? backgrounds;

  factory ImageModelFeatures.fromJson(Map<String, dynamic> json) =>
      ImageModelFeatures(
        generation: json['generation'] as bool?,
        editing: json['editing'] as bool?,
        referenceImages: json['referenceImages'] as int?,
        sizes: ModelFeatures._strings(json['sizes']),
        flexibleSizes: json['flexibleSizes'] as bool?,
        qualities: ModelFeatures._strings(json['qualities']),
        formats: ModelFeatures._strings(json['formats']),
        backgrounds: ModelFeatures._strings(json['backgrounds']),
      );

  Map<String, dynamic> toJson() => {
        if (generation != null) 'generation': generation,
        if (editing != null) 'editing': editing,
        if (referenceImages != null) 'referenceImages': referenceImages,
        if (sizes != null) 'sizes': sizes,
        if (flexibleSizes != null) 'flexibleSizes': flexibleSizes,
        if (qualities != null) 'qualities': qualities,
        if (formats != null) 'formats': formats,
        if (backgrounds != null) 'backgrounds': backgrounds,
      };
}
