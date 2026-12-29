import 'model_capability_override.dart';
import 'model_features.dart';

/// A documented model specification shipped with the application.
/// Limits and capabilities are reference facts; a service may impose tighter limits.
class BuiltinModelSpec {
  const BuiltinModelSpec({
    required this.sourceUrl,
    required this.checkedOn,
    this.limits = const ModelCapabilityOverride(),
    this.features = const ModelFeatures(),
    this.dedicatedImageGeneration = false,
  });

  final String sourceUrl;
  final String checkedOn;
  final ModelCapabilityOverride limits;
  final ModelFeatures features;

  /// Documents an image generation model whose text may accompany images.
  final bool dedicatedImageGeneration;
}

/// Exact IDs only. Moving aliases are checked against provider metadata when available.
abstract final class BuiltinModelCatalog {
  static const checkedOn = '2026-12-28';
  static const version = 1;

  static const _openAiImage = BuiltinModelSpec(
    sourceUrl: 'https://developers.openai.com/api/docs/guides/image-generation',
    checkedOn: checkedOn,
    dedicatedImageGeneration: true,
    features: ModelFeatures(
      inputModalities: ['text', 'image'],
      outputModalities: ['image'],
      image: ImageModelFeatures(
        generation: true,
        editing: true,
        sizes: ['1024x1024', '1536x1024', '1024x1536'],
        flexibleSizes: true,
        qualities: ['auto', 'low', 'medium', 'high'],
        formats: ['png', 'jpeg', 'webp'],
        backgrounds: ['auto', 'opaque', 'transparent'],
      ),
    ),
  );

  static const _modernImageFeatures = ModelFeatures(
    inputModalities: ['text', 'image'],
    outputModalities: ['image'],
    image: ImageModelFeatures(
      generation: true,
      editing: true,
      sizes: ['1024x1024', '1536x1024', '1024x1536'],
      flexibleSizes: true,
      qualities: ['auto', 'low', 'medium', 'high', 'xhigh', 'max'],
      formats: ['png', 'jpeg', 'webp'],
      backgrounds: ['auto', 'opaque', 'transparent'],
    ),
  );

  // Google's quickstart documents these as image generation models. OpenRouter
  // lists the same models in its public directory under the google/ prefix.
  static const _geminiImage = BuiltinModelSpec(
    sourceUrl:
        'https://github.com/google-gemini/cookbook/blob/c094b75972b53c56e3dbe4b21b34ba612e1aa293/quickstarts/Get_Started_Nano_Banana.ipynb',
    checkedOn: '2026-12-29',
    dedicatedImageGeneration: true,
  );

  static const Map<String, BuiltinModelSpec> models = {
    'gpt-6-luna': BuiltinModelSpec(
      sourceUrl: 'https://developers.openai.com/api/docs/models/gpt-6-luna',
      checkedOn: '2026-12-29',
      limits: ModelCapabilityOverride(
        contextWindowTotal: 1050000,
        maxInputTokens: 922000,
        maxOutputTokens: 128000,
      ),
    ),
    'gpt-5.4': BuiltinModelSpec(
      sourceUrl: 'https://developers.openai.com/api/docs/models/gpt-5.4',
      checkedOn: checkedOn,
      limits: ModelCapabilityOverride(
          contextWindowTotal: 1050000, maxOutputTokens: 128000),
      features: ModelFeatures(
          inputModalities: ['text', 'image'],
          outputModalities: ['text'],
          tools: true,
          parallelTools: true,
          reasoningLevels: ['none', 'low', 'medium', 'high', 'xhigh'],
          canDisableThinking: true,
          temperature: false,
          topP: false),
    ),
    'gpt-5.4-2026-03-05': BuiltinModelSpec(
      sourceUrl: 'https://developers.openai.com/api/docs/models/gpt-5.4',
      checkedOn: checkedOn,
      limits: ModelCapabilityOverride(
          contextWindowTotal: 1050000, maxOutputTokens: 128000),
      features: ModelFeatures(
          inputModalities: ['text', 'image'],
          outputModalities: ['text'],
          tools: true,
          parallelTools: true,
          reasoningLevels: ['none', 'low', 'medium', 'high', 'xhigh'],
          canDisableThinking: true,
          temperature: false,
          topP: false),
    ),
    'gpt-4.1': BuiltinModelSpec(
      sourceUrl: 'https://developers.openai.com/api/docs/models/gpt-4.1',
      checkedOn: checkedOn,
      limits: ModelCapabilityOverride(
          contextWindowTotal: 1047576, maxOutputTokens: 32768),
      features: ModelFeatures(
          inputModalities: ['text', 'image'],
          outputModalities: ['text'],
          tools: true,
          parallelTools: true,
          reasoningLevels: [],
          temperature: true,
          topP: true),
    ),
    'claude-sonnet-4-6': BuiltinModelSpec(
      sourceUrl:
          'https://platform.claude.com/docs/en/models/sonnet-4-6/overview',
      checkedOn: checkedOn,
      limits: ModelCapabilityOverride(
          contextWindowTotal: 1000000, maxOutputTokens: 128000),
      features: ModelFeatures(
          inputModalities: ['text', 'image'],
          outputModalities: ['text'],
          tools: true,
          reasoningLevels: ['low', 'medium', 'high', 'max'],
          adaptiveThinking: true,
          canDisableThinking: true),
    ),
    'claude-opus-4-6': BuiltinModelSpec(
      sourceUrl: 'https://platform.claude.com/docs/en/models/opus-4-6/overview',
      checkedOn: checkedOn,
      limits: ModelCapabilityOverride(
          contextWindowTotal: 1000000, maxOutputTokens: 128000),
      features: ModelFeatures(
          inputModalities: ['text', 'image'],
          outputModalities: ['text'],
          tools: true,
          reasoningLevels: ['low', 'medium', 'high', 'max'],
          adaptiveThinking: true,
          canDisableThinking: true),
    ),
    'claude-opus-4-7': BuiltinModelSpec(
      sourceUrl: 'https://platform.claude.com/docs/en/models/opus-4-7/overview',
      checkedOn: checkedOn,
      limits: ModelCapabilityOverride(
          contextWindowTotal: 1000000, maxOutputTokens: 128000),
      features: ModelFeatures(
          inputModalities: ['text', 'image'],
          outputModalities: ['text'],
          tools: true,
          reasoningLevels: ['low', 'medium', 'high', 'xhigh', 'max'],
          adaptiveThinking: true,
          canDisableThinking: true),
    ),
    'claude-haiku-4-5': BuiltinModelSpec(
      sourceUrl:
          'https://platform.claude.com/docs/en/models/haiku-4-5/overview',
      checkedOn: checkedOn,
      limits: ModelCapabilityOverride(
          contextWindowTotal: 200000, maxOutputTokens: 64000),
      features: ModelFeatures(
          inputModalities: ['text', 'image'],
          outputModalities: ['text'],
          tools: true,
          reasoningLevels: [],
          canDisableThinking: true),
    ),
    'claude-haiku-4-5-20251001': BuiltinModelSpec(
      sourceUrl:
          'https://platform.claude.com/docs/en/models/haiku-4-5/overview',
      checkedOn: checkedOn,
      limits: ModelCapabilityOverride(
          contextWindowTotal: 200000, maxOutputTokens: 64000),
      features: ModelFeatures(
          inputModalities: ['text', 'image'],
          outputModalities: ['text'],
          tools: true,
          reasoningLevels: [],
          canDisableThinking: true),
    ),
    'deepseek-flash': BuiltinModelSpec(
      sourceUrl: 'https://api-docs.deepseek.com/api/list-models/',
      checkedOn: checkedOn,
      limits: ModelCapabilityOverride(
          contextWindowTotal: 1048576, maxOutputTokens: 393216),
      features: ModelFeatures(
          inputModalities: ['text', 'image'],
          outputModalities: ['text'],
          tools: true,
          reasoningLevels: ['low', 'high', 'max'],
          canDisableThinking: true,
          chatThinkingToggle: true,
          temperature: false),
    ),
    'deepseek-v4-pro': BuiltinModelSpec(
      sourceUrl: 'https://api-docs.deepseek.com/api/list-models/',
      checkedOn: checkedOn,
      limits: ModelCapabilityOverride(
          contextWindowTotal: 1048576, maxOutputTokens: 393216),
      features: ModelFeatures(
          inputModalities: ['text'],
          outputModalities: ['text'],
          tools: true,
          reasoningLevels: ['low', 'high', 'max'],
          canDisableThinking: true,
          chatThinkingToggle: true,
          temperature: false),
    ),
    // The official service routes this legacy alias to the current Flash model.
    'deepseek-v4-flash': BuiltinModelSpec(
      sourceUrl: 'https://api-docs.deepseek.com/quick_start/pricing/',
      checkedOn: checkedOn,
      limits: ModelCapabilityOverride(
          contextWindowTotal: 1048576, maxOutputTokens: 393216),
      features: ModelFeatures(
          inputModalities: ['text', 'image'],
          outputModalities: ['text'],
          tools: true,
          reasoningLevels: ['low', 'high', 'max'],
          canDisableThinking: true,
          chatThinkingToggle: true,
          temperature: false),
    ),
    'MiniMax-M4': BuiltinModelSpec(
      sourceUrl: 'https://platform.minimax.io/docs/guides/text-models-matrix',
      checkedOn: checkedOn,
      limits: ModelCapabilityOverride(
          contextWindowTotal: 1000000, maxOutputTokens: 256000),
      features: ModelFeatures(
          inputModalities: ['text', 'image', 'video'],
          outputModalities: ['text'],
          tools: true,
          reasoningLevels: ['low', 'medium', 'high', 'xhigh', 'max'],
          adaptiveThinking: true,
          canDisableThinking: false,
          temperature: false),
    ),
    'gpt-image-2': _openAiImage,
    'gpt-image-2-2026-04-21': _openAiImage,
    'gpt-image-2.6-flare': BuiltinModelSpec(
      sourceUrl:
          'https://developers.openai.com/api/docs/models/gpt-image-2.6-flare',
      checkedOn: checkedOn,
      dedicatedImageGeneration: true,
      features: _modernImageFeatures,
    ),
    'gpt-image-2.6-sunburst': BuiltinModelSpec(
      sourceUrl:
          'https://developers.openai.com/api/docs/models/gpt-image-2.6-sunburst',
      checkedOn: checkedOn,
      dedicatedImageGeneration: true,
      features: _modernImageFeatures,
    ),
    'gemini-nano-banana-3': _geminiImage,
    'google/gemini-nano-banana-3': _geminiImage,
    'google/gemini-nano-banana-3:batch': _geminiImage,
    'gemini-nano-banana-2.1': _geminiImage,
    'google/gemini-nano-banana-2.1': _geminiImage,
    'google/gemini-nano-banana-2.1:batch': _geminiImage,
    'gemini-3.1-flash-lite-image': _geminiImage,
    'google/gemini-3.1-flash-lite-image': _geminiImage,
    'google/gemini-3.1-flash-lite-image:batch': _geminiImage,
    'google/gemini-3.1-flash-image': BuiltinModelSpec(
      sourceUrl: 'https://openrouter.ai/google/gemini-3.1-flash-image',
      checkedOn: '2026-12-29',
      dedicatedImageGeneration: true,
    ),
    'google/gemini-3-pro-image': BuiltinModelSpec(
      sourceUrl: 'https://openrouter.ai/google/gemini-3-pro-image',
      checkedOn: '2026-12-29',
      dedicatedImageGeneration: true,
    ),
    'google/gemini-2.5-flash-image': BuiltinModelSpec(
      sourceUrl: 'https://openrouter.ai/google/gemini-2.5-flash-image',
      checkedOn: '2026-12-29',
      dedicatedImageGeneration: true,
    ),
  };

  static BuiltinModelSpec? lookup(String id) => models[id.trim()];
}
