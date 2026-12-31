import 'dart:collection';

import '../../models/tool/tool_result.dart';
import 'web_search_types.dart';

/// Bounded in-memory TTL cache for search responses and provider cooldowns.
class WebSearchCache {
  WebSearchCache({
    this.ttl = const Duration(minutes: 15),
    this.cooldownDuration = const Duration(minutes: 5),
    this.maxEntries = 64,
    DateTime Function()? nowProvider,
  }) : _now = nowProvider ?? DateTime.now;

  final Duration ttl;
  final Duration cooldownDuration;
  final int maxEntries;
  final DateTime Function() _now;

  final LinkedHashMap<String, _CacheEntry> _entries = LinkedHashMap();
  final Map<WebSearchProviderId, DateTime> _cooldowns = {};

  /// Looks up a fresh cached result, returning null on miss or expiry.
  ToolResult? get(String key) {
    final entry = _entries[key];
    if (entry == null) return null;
    if (_now().isAfter(entry.expiresAt)) {
      _entries.remove(key);
      return null;
    }
    // Promote on hit to keep hot queries in the bounded LRU map.
    _entries.remove(key);
    _entries[key] = entry;
    return entry.result;
  }

  /// Stores a successful result under [key], evicting the oldest entry if full.
  void put(String key, ToolResult result) {
    if (maxEntries <= 0 || result.status != ToolExecutionStatus.success) return;
    _entries.remove(key);
    while (_entries.length >= maxEntries) {
      _entries.remove(_entries.keys.first);
    }
    _entries[key] = _CacheEntry(
      result: result,
      expiresAt: _now().add(ttl),
    );
  }

  /// Marks [provider] as temporarily cooled down after quota/rate-limit errors.
  void markCooldown(WebSearchProviderId provider, {Duration? duration}) {
    final window = duration ?? cooldownDuration;
    if (window <= Duration.zero) return;
    _cooldowns[provider] = _now().add(window);
  }

  /// Clears any active cooldown for [provider].
  void clearCooldown(WebSearchProviderId provider) {
    _cooldowns.remove(provider);
  }

  /// Whether [provider] is currently inside a transient cooldown window.
  bool isCoolingDown(WebSearchProviderId provider) {
    final until = _cooldowns[provider];
    if (until == null) return false;
    if (!_now().isBefore(until)) {
      _cooldowns.remove(provider);
      return false;
    }
    return true;
  }

  void clear() {
    _entries.clear();
    _cooldowns.clear();
  }

  static String buildKey({
    required String query,
    required int maxResults,
    required bool includeImages,
    required String routingFingerprint,
    WebSearchOptions? options,
  }) {
    final normalizedQuery =
        query.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    return [
      routingFingerprint,
      includeImages ? 'img' : 'txt',
      'n=$maxResults',
      if (options != null && !options.isEmpty) options.cacheKey,
      normalizedQuery,
    ].join('\u0000');
  }
}

class _CacheEntry {
  const _CacheEntry({
    required this.result,
    required this.expiresAt,
  });

  final ToolResult result;
  final DateTime expiresAt;
}
