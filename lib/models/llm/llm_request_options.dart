import 'llm_cache_request_options.dart';

/// Request-scoped options derived from runtime model budgets and call intent.
class LlmRequestOptions {
  /// Max tokens the upstream API may spend on output for this request.
  final int? maxOutputTokens;

  /// Whether provider-side hidden thinking / reasoning should stay enabled.
  final bool allowReasoning;

  /// Validated native effort, or null to use the service default.
  final String? reasoningEffort;

  /// Whether the selected model supports adaptive thinking.
  final bool adaptiveThinking;

  /// Whether Chat Completions uses a thinking object for the off setting.
  final bool chatThinkingToggle;

  /// Whether parallel tool calls are supported by this model.
  final bool allowParallelTools;

  /// Null means the model's tool support is unknown.
  final bool? supportsTools;

  /// Null means the model's image input support is unknown.
  /// Ephemeral tool visual observations are only attached when explicitly true.
  final bool? supportsImageInput;

  /// Cache-related request controls for this call.
  final LlmCacheRequestOptions cache;

  const LlmRequestOptions({
    this.maxOutputTokens,
    this.allowReasoning = true,
    this.reasoningEffort,
    this.adaptiveThinking = false,
    this.chatThinkingToggle = false,
    this.allowParallelTools = true,
    this.supportsTools,
    this.supportsImageInput,
    this.cache = const LlmCacheRequestOptions(),
  });
}
