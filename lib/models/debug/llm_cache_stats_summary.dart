/// Aggregate cache hit metrics for a group of LLM requests.
class LlmCacheStatsSummary {
  /// Number of completed transport requests in the sample.
  final int totalRequests;

  /// Number of requests with an explicit cache read count.
  final int requestsWithCacheUsage;

  /// Number of requests reporting a positive number of cache reads.
  final int hitRequests;

  /// Input tokens from requests with comparable input and cache read counts.
  final int totalInputTokens;

  /// Cache read tokens from the same requests as [totalInputTokens].
  final int hitInputTokens;

  const LlmCacheStatsSummary({
    required this.totalRequests,
    required this.requestsWithCacheUsage,
    required this.hitRequests,
    required this.totalInputTokens,
    required this.hitInputTokens,
  });

  /// Share of requests with a positive cache read among reporting requests.
  double? get requestHitRate =>
      requestsWithCacheUsage == 0 ? null : hitRequests / requestsWithCacheUsage;

  /// Share of reported input tokens that were read from cache.
  double? get tokenHitRate =>
      totalInputTokens == 0 ? null : hitInputTokens / totalInputTokens;
}
