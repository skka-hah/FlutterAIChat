/// Parsed cache-related facts for one `llm.request.done` trace entry.
class LlmCacheRequestRecord {
  const LlmCacheRequestRecord({
    required this.timestamp,
    this.apiStyle,
    this.modelName,
    this.purpose,
    this.cacheStrategy,
    this.estimatedInputTokens,
    this.inputTokens,
    this.outputTokens,
    this.cachedInputTokens,
    this.cacheReadInputTokens,
    this.cacheWriteInputTokens,
    this.cacheMissInputTokens,
    this.reportedTotalInputTokens,
    this.reportedHitInputTokens,
    this.reportedUncachedInputTokens,
    this.totalMs,
    this.firstChunkMs,
    this.requestId,
    this.groupId,
    this.turnId,
    this.prefixChange,
    this.prefixScope,
    this.sharedContextItems,
    this.previousContextItems,
  });

  final DateTime timestamp;
  final String? apiStyle;
  final String? modelName;
  final String? purpose;
  final String? cacheStrategy;
  final int? estimatedInputTokens;

  /// Raw provider input count. Anthropic excludes cache reads and writes.
  final int? inputTokens;

  /// Generated tokens reported by the provider for this request.
  final int? outputTokens;
  final int? cachedInputTokens;
  final int? cacheReadInputTokens;
  final int? cacheWriteInputTokens;
  final int? cacheMissInputTokens;
  final int? reportedTotalInputTokens;
  final int? reportedHitInputTokens;
  final int? reportedUncachedInputTokens;
  final int? totalMs;
  final int? firstChunkMs;

  /// Local model transport request ID, when available.
  final String? requestId;

  /// Owning local conversation recorded by the planner request scope.
  final int? groupId;

  /// Owning local turn recorded when the planner request started.
  final int? turnId;

  /// Result and scope of comparing the request with the previous app request.
  final String? prefixChange;
  final String? prefixScope;

  /// Shared and previous counts of whole native message or input items.
  final int? sharedContextItems;
  final int? previousContextItems;

  /// Tokens the provider read from its cache. Null means no cache read count.
  int? get hitInputTokens =>
      reportedHitInputTokens ?? cacheReadInputTokens ?? cachedInputTokens;

  /// Provider input including tokens read from or written to cache.
  int? get totalInputTokens {
    final total = reportedTotalInputTokens ?? inputTokens;
    if (reportedTotalInputTokens == null &&
        total != null &&
        apiStyle == 'anthropicMessages') {
      return total + (cacheReadInputTokens ?? 0) + (cacheWriteInputTokens ?? 0);
    }
    return total;
  }

  /// Input not read from cache, including tokens written on this request.
  int? get uncachedInputTokens {
    final reported = reportedUncachedInputTokens ?? cacheMissInputTokens;
    if (reported != null) return reported;
    final total = totalInputTokens;
    final hit = hitInputTokens;
    if (total == null || hit == null) return null;
    final uncached = total - hit;
    return uncached >= 0 ? uncached : null;
  }
}
