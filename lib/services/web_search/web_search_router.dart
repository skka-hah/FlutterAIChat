import 'dart:async';

import 'package:http/http.dart' as http;

import '../../models/tool/tool_result.dart';
import '../default_tool_adapters.dart';
import 'web_search_adapters.dart';
import 'web_search_cache.dart';
import 'web_search_config_resolver.dart';
import 'web_search_types.dart';

/// Multi-provider web search orchestrator with short-lived caching, quota
/// cooldowns, automatic failover, and domain/image capability routing.
class WebSearchRouter {
  factory WebSearchRouter({
    required Future<Map<String, dynamic>> Function() loadAdditionalConfig,
    http.Client? client,
    bool Function()? canStartRequest,
    WebSearchCache? cache,
    Map<WebSearchProviderId, StructuredProviderWebSearcher>? customAdapters,
    Duration searchTimeout = const Duration(seconds: 15),
    Duration imageSearchTimeout = const Duration(seconds: 30),
    DateTime Function()? nowProvider,
  }) {
    final ownedClient = client == null ? http.Client() : null;
    final sharedClient = client ?? ownedClient!;
    return WebSearchRouter._(
      loadAdditionalConfig: loadAdditionalConfig,
      ownedClient: ownedClient,
      sharedClient: sharedClient,
      canStartRequest: canStartRequest,
      cache: cache,
      customAdapters: customAdapters,
      searchTimeout: searchTimeout,
      imageSearchTimeout: imageSearchTimeout,
      nowProvider: nowProvider,
    );
  }

  WebSearchRouter._({
    required Future<Map<String, dynamic>> Function() loadAdditionalConfig,
    required http.Client? ownedClient,
    required http.Client sharedClient,
    bool Function()? canStartRequest,
    WebSearchCache? cache,
    Map<WebSearchProviderId, StructuredProviderWebSearcher>? customAdapters,
    Duration searchTimeout = const Duration(seconds: 15),
    Duration imageSearchTimeout = const Duration(seconds: 30),
    DateTime Function()? nowProvider,
  })  : _loadAdditionalConfig = loadAdditionalConfig,
        _ownedClient = ownedClient,
        _canStartRequest = canStartRequest,
        _cache = cache ?? WebSearchCache(nowProvider: nowProvider),
        _adapters = {
          WebSearchProviderId.tavily: _wrapTavily(
            buildTavilyWebSearcher(
              client: sharedClient,
              canStartRequest: canStartRequest,
              searchTimeout: searchTimeout,
              imageSearchTimeout: imageSearchTimeout,
            ),
          ),
          WebSearchProviderId.exa: buildExaWebSearcher(
            client: sharedClient,
            canStartRequest: canStartRequest,
            searchTimeout: searchTimeout,
            nowProvider: nowProvider,
          ),
          WebSearchProviderId.brave: buildBraveWebSearcher(
            client: sharedClient,
            canStartRequest: canStartRequest,
            searchTimeout: searchTimeout,
          ),
          WebSearchProviderId.serper: buildSerperWebSearcher(
            client: sharedClient,
            canStartRequest: canStartRequest,
            searchTimeout: searchTimeout,
          ),
          WebSearchProviderId.searxng: buildSearxngWebSearcher(
            client: sharedClient,
            canStartRequest: canStartRequest,
            searchTimeout: searchTimeout,
          ),
          WebSearchProviderId.openalex: buildOpenAlexWebSearcher(
            client: sharedClient,
            canStartRequest: canStartRequest,
            searchTimeout: searchTimeout,
            nowProvider: nowProvider,
          ),
          WebSearchProviderId.wikimedia: buildWikimediaImageSearcher(
            client: sharedClient,
            canStartRequest: canStartRequest,
            imageSearchTimeout: imageSearchTimeout,
          ),
          ...?customAdapters,
        };

  final Future<Map<String, dynamic>> Function() _loadAdditionalConfig;
  final http.Client? _ownedClient;
  final bool Function()? _canStartRequest;
  final WebSearchCache _cache;
  final Map<WebSearchProviderId, StructuredProviderWebSearcher> _adapters;
  static const _resolver = WebSearchConfigResolver();

  /// Releases the shared HTTP client owned by this router, if any.
  void close() {
    _ownedClient?.close();
  }

  /// Executes a web or image search across configured providers with caching
  /// and failover.
  Future<ToolResult> search({
    required String query,
    int? maxResults,
    bool includeImages = false,
    WebSearchOptions? options,
    bool bypassCache = false,
  }) async {
    if (_canStartRequest?.call() == false) {
      return ToolResult(
        toolName: 'web_search',
        status: ToolExecutionStatus.failure,
        summary: '联网搜索已取消',
        data: {
          'query': query,
          'reason': 'tool_cancelled',
        },
        errorMessage: 'tool_cancelled',
      );
    }

    final additionalConfig = await _loadAdditionalConfig();
    if (_canStartRequest?.call() == false) {
      return ToolResult(
        toolName: 'web_search',
        status: ToolExecutionStatus.failure,
        summary: '联网搜索已取消',
        data: {
          'query': query,
          'reason': 'tool_cancelled',
        },
        errorMessage: 'tool_cancelled',
      );
    }

    final config = _resolver.resolve(additionalConfig);
    final effectiveMaxResults = (maxResults ?? 5).clamp(1, 10);

    if (config.unsupportedPrimaryProvider != null &&
        !(includeImages && config.wikimediaImagesEnabled) &&
        !(options?.topic == WebSearchTopic.academic && config.openAlexEnabled)) {
      return ToolResult(
        toolName: 'web_search',
        status: ToolExecutionStatus.failure,
        summary: '联网搜索失败',
        data: {
          'query': query,
          'provider': config.unsupportedPrimaryProvider,
          'reason': 'unsupported_provider',
        },
        errorMessage: 'unsupported_provider',
      );
    }

    final candidates = includeImages
        ? config.resolveImageCandidates()
        : config.resolveTextCandidates(options: options);
    if (candidates.isEmpty) {
      return ToolResult(
        toolName: 'web_search',
        status: ToolExecutionStatus.failure,
        summary: '联网搜索失败',
        data: {
          'query': query,
          'provider': config.primaryProvider.id,
          'reason': config.primaryProvider.requiresBaseUrl
              ? 'missing_base_url'
              : 'missing_api_key',
        },
        errorMessage: config.primaryProvider.requiresBaseUrl
            ? 'missing_base_url'
            : 'missing_api_key',
      );
    }

    final cacheKey = WebSearchCache.buildKey(
      query: query,
      maxResults: effectiveMaxResults,
      includeImages: includeImages,
      routingFingerprint: config.routingFingerprint,
      options: options,
    );
    if (!bypassCache) {
      final cached = _cache.get(cacheKey);
      if (cached != null) return cached;
    }

    // Put non-cooling providers first; keep cooled ones as last resort so a
    // single configured provider can still be retried if needed.
    final active = <WebSearchProviderConfig>[];
    final cooling = <WebSearchProviderConfig>[];
    for (final candidate in candidates) {
      if (_cache.isCoolingDown(candidate.provider)) {
        cooling.add(candidate);
      } else {
        active.add(candidate);
      }
    }
    final ordered = [...active, ...cooling];

    ToolResult? lastFailure;
    ToolResult? emptySpecializedResult;
    final attempted = <String>[];

    for (var i = 0; i < ordered.length; i++) {
      if (_canStartRequest?.call() == false) {
        return ToolResult(
          toolName: 'web_search',
          status: ToolExecutionStatus.failure,
          summary: '联网搜索已取消',
          data: {
            'query': query,
            'provider': ordered[i].provider.id,
            'reason': 'tool_cancelled',
          },
          errorMessage: 'tool_cancelled',
        );
      }
      final candidate = ordered[i];
      final adapter = _adapters[candidate.provider];
      if (adapter == null) continue;
      attempted.add(candidate.provider.id);

      final result = await adapter(
        query: query,
        apiKey: candidate.apiKey,
        baseUrl: candidate.baseUrl,
        maxResults: effectiveMaxResults,
        includeImages: includeImages,
        options: options,
      );

      if (result.status == ToolExecutionStatus.success) {
        _cache.clearCooldown(candidate.provider);
        // If OpenAlex succeeded with 0 works and a general fallback exists,
        // try the next engine so non-indexed technical queries still get hits.
        if (candidate.provider == WebSearchProviderId.openalex &&
            _isEmptyResultList(result) &&
            i + 1 < ordered.length) {
          emptySpecializedResult = result;
          continue;
        }
        final enriched = attempted.length > 1
            ? ToolResult(
                toolName: result.toolName,
                status: result.status,
                summary: result.summary,
                data: {
                  ...result.data,
                  'attemptedProviders': attempted,
                },
                errorMessage: result.errorMessage,
              )
            : result;
        if (!bypassCache) {
          _cache.put(cacheKey, enriched);
        }
        return enriched;
      }

      final reason =
          result.errorMessage ?? result.data['reason']?.toString() ?? '';
      if (reason == 'tool_cancelled') {
        return result;
      }
      if (_isQuotaOrRateLimitReason(reason)) {
        _cache.markCooldown(candidate.provider);
      }
      lastFailure = result;
      if (!_shouldFailover(reason)) {
        break;
      }
    }

    if (emptySpecializedResult != null) {
      return emptySpecializedResult;
    }

    final failure = lastFailure ??
        ToolResult(
          toolName: 'web_search',
          status: ToolExecutionStatus.failure,
          summary: '联网搜索失败',
          data: {
            'query': query,
            'reason': 'search_failed',
          },
          errorMessage: 'search_failed',
        );
    if (attempted.length > 1) {
      return ToolResult(
        toolName: failure.toolName,
        status: failure.status,
        summary: failure.summary,
        data: {
          ...failure.data,
          'attemptedProviders': attempted,
        },
        errorMessage: failure.errorMessage,
      );
    }
    return failure;
  }

  /// Probes a single provider configuration directly from Settings without
  /// touching cache or cooldown state.
  Future<ToolResult> testProvider(
    WebSearchProviderConfig config, {
    String query = 'OpenAI',
  }) async {
    final adapter = _adapters[config.provider];
    if (adapter == null) {
      return ToolResult(
        toolName: 'web_search',
        status: ToolExecutionStatus.failure,
        summary: '联网搜索失败',
        data: {
          'query': query,
          'provider': config.provider.id,
          'reason': 'unsupported_provider',
        },
        errorMessage: 'unsupported_provider',
      );
    }
    return adapter(
      query: query,
      apiKey: config.apiKey,
      baseUrl: config.baseUrl,
      maxResults: 1,
      includeImages: config.provider == WebSearchProviderId.wikimedia,
    );
  }

  static bool _isEmptyResultList(ToolResult result) {
    final raw = result.data['results'];
    return raw is List && raw.isEmpty;
  }

  static bool _isQuotaOrRateLimitReason(String reason) =>
      reason == 'http_402' || reason == 'http_429' || reason == 'http_432';

  static bool _shouldFailover(String reason) {
    if (reason.isEmpty) return true;
    if (reason == 'tool_cancelled') return false;
    return _isQuotaOrRateLimitReason(reason) ||
        reason == 'http_401' ||
        reason == 'http_403' ||
        reason == 'search_timeout' ||
        reason == 'network_error' ||
        reason == 'invalid_response' ||
        reason == 'missing_api_key' ||
        reason == 'missing_base_url' ||
        reason.startsWith('http_5');
  }

  static StructuredProviderWebSearcher _wrapTavily(
    ProviderWebSearcher tavily,
  ) {
    return ({
      required query,
      apiKey,
      baseUrl,
      maxResults,
      includeImages = false,
      options,
    }) =>
        tavily(
          query: query,
          apiKey: apiKey,
          baseUrl: baseUrl,
          maxResults: maxResults,
          includeImages: includeImages,
          options: options,
        );
  }
}
