/// Normalized cache usage extracted from a provider response.
class LlmCacheUsage {
  /// Provider-reported input tokens, which may exclude cache reads and writes.
  final int? inputTokens;

  /// Input tokens across cached, cache creation and other uncached input.
  final int? totalInputTokens;

  /// Provider-reported output tokens.
  final int? outputTokens;

  /// OpenAI-style cached input tokens.
  final int? cachedInputTokens;

  /// Anthropic-style cache read tokens.
  final int? cacheReadInputTokens;

  /// Anthropic-style cache write tokens.
  final int? cacheWriteInputTokens;

  /// DeepSeek-like cache miss tokens.
  final int? cacheMissInputTokens;

  /// Raw usage object preserved for debugging.
  final Map<String, dynamic> rawUsage;

  const LlmCacheUsage({
    this.inputTokens,
    int? totalInputTokens,
    this.outputTokens,
    this.cachedInputTokens,
    this.cacheReadInputTokens,
    this.cacheWriteInputTokens,
    this.cacheMissInputTokens,
    this.rawUsage = const {},
  }) : totalInputTokens = totalInputTokens ?? inputTokens;

  /// Tokens served from cache. Provider aliases can describe the same tokens.
  int? get cacheHitInputTokens {
    final cached = cachedInputTokens;
    final read = cacheReadInputTokens;
    if (cached == null || read == null) return read ?? cached;
    return cached > read ? cached : read;
  }

  /// Tokens not served from cache, including tokens written in this request.
  int? get cacheUncachedInputTokens {
    final total = totalInputTokens;
    final hit = cacheHitInputTokens;
    if (total == null || hit == null || hit < 0 || hit > total) return null;
    return total - hit;
  }
}
