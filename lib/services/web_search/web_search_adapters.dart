import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../../models/tool/tool_result.dart';
import '../web_search_images.dart';
import 'web_search_types.dart';

const int _maxSearchResponseBytes = 4 * 1024 * 1024;

/// Unified provider-level search callback accepting runtime credentials and
/// optional structured filters.
typedef StructuredProviderWebSearcher = Future<ToolResult> Function({
  required String query,
  String? apiKey,
  String? baseUrl,
  int? maxResults,
  bool includeImages,
  WebSearchOptions? options,
});

/// Builds an Exa AI search adapter (`POST /search`).
///
/// Uses `type: auto` with compact `highlights` to keep token and credit cost
/// bounded while mapping structured topic/time/domain filters natively.
StructuredProviderWebSearcher buildExaWebSearcher({
  http.Client? client,
  bool Function()? canStartRequest,
  Duration searchTimeout = const Duration(seconds: 15),
  DateTime Function()? nowProvider,
}) {
  final resolvedClient = client ?? http.Client();
  final now = nowProvider ?? DateTime.now;

  return ({
    required String query,
    String? apiKey,
    String? baseUrl,
    int? maxResults,
    bool includeImages = false,
    WebSearchOptions? options,
  }) async {
    if (canStartRequest?.call() == false) {
      return _cancelledResult(query, WebSearchProviderId.exa.id);
    }
    final normalizedApiKey = apiKey?.trim() ?? '';
    if (normalizedApiKey.isEmpty) {
      return _missingApiKeyResult(query, WebSearchProviderId.exa.id);
    }
    final endpoint = _resolveEndpoint(
      baseUrl,
      WebSearchProviderId.exa.defaultBaseUrl,
    );
    if (endpoint == null) {
      return _failureResult(
        query: query,
        provider: WebSearchProviderId.exa.id,
        reason: 'invalid_base_url',
      );
    }

    final payload = <String, dynamic>{
      'query': query,
      'type': 'auto',
      'numResults': (maxResults ?? 5).clamp(1, 10),
      'contents': const {
        'highlights': {
          'numSentences': 3,
          'highlightsPerUrl': 2,
        },
      },
    };
    final category = switch (options?.topic) {
      WebSearchTopic.academic => 'research paper',
      WebSearchTopic.news => 'news',
      _ => null,
    };
    if (category != null) payload['category'] = category;
    if (options?.timeRange case final range?) {
      final since = now().toUtc().subtract(range.lookback);
      payload['startPublishedDate'] = since.toIso8601String();
    }
    if (options != null && options.includeDomains.isNotEmpty) {
      payload['includeDomains'] = options.includeDomains;
    }
    if (options != null && options.excludeDomains.isNotEmpty) {
      payload['excludeDomains'] = options.excludeDomains;
    }

    final abort = Completer<void>();
    try {
      final request = http.AbortableRequest(
        'POST',
        endpoint,
        abortTrigger: abort.future,
      )
        ..followRedirects = false
        ..headers['Content-Type'] = 'application/json'
        ..headers['x-api-key'] = normalizedApiKey
        ..body = jsonEncode(payload);
      final response = await _sendBoundedRequest(
        resolvedClient,
        request,
        timeout: searchTimeout,
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        return _httpFailureResult(
          query: query,
          provider: WebSearchProviderId.exa.id,
          statusCode: response.statusCode,
        );
      }
      final decoded =
          jsonDecode(utf8.decode(response.bodyBytes, allowMalformed: true));
      final rawResults =
          decoded is Map<String, dynamic> ? decoded['results'] : null;
      if (decoded is! Map<String, dynamic> ||
          rawResults is! List ||
          (rawResults.isNotEmpty && !rawResults.any((item) => item is Map))) {
        return _failureResult(
          query: query,
          provider: WebSearchProviderId.exa.id,
          reason: 'invalid_response',
        );
      }
      final results = rawResults
          .whereType<Map>()
          .map((item) => _mapExaResult(Map<String, dynamic>.from(item)))
          .where((row) =>
              (row['url'] as String).isNotEmpty ||
              (row['title'] as String).isNotEmpty)
          .toList(growable: false);
      return ToolResult(
        toolName: 'web_search',
        status: ToolExecutionStatus.success,
        summary: '已执行联网搜索',
        data: {
          'query': query,
          'provider': WebSearchProviderId.exa.id,
          'results': results,
        },
      );
    } catch (error) {
      return _exceptionResult(
        query: query,
        provider: WebSearchProviderId.exa.id,
        error: error,
        abort: abort,
      );
    }
  };
}

/// Builds a Brave Search adapter (`GET /res/v1/web/search`).
StructuredProviderWebSearcher buildBraveWebSearcher({
  http.Client? client,
  bool Function()? canStartRequest,
  Duration searchTimeout = const Duration(seconds: 15),
}) {
  final resolvedClient = client ?? http.Client();

  return ({
    required String query,
    String? apiKey,
    String? baseUrl,
    int? maxResults,
    bool includeImages = false,
    WebSearchOptions? options,
  }) async {
    if (canStartRequest?.call() == false) {
      return _cancelledResult(query, WebSearchProviderId.brave.id);
    }
    final normalizedApiKey = apiKey?.trim() ?? '';
    if (normalizedApiKey.isEmpty) {
      return _missingApiKeyResult(query, WebSearchProviderId.brave.id);
    }
    final endpoint = _resolveEndpoint(
      baseUrl,
      WebSearchProviderId.brave.defaultBaseUrl,
    );
    if (endpoint == null) {
      return _failureResult(
        query: query,
        provider: WebSearchProviderId.brave.id,
        reason: 'invalid_base_url',
      );
    }

    final effectiveQuery =
        options?.applyDomainOperatorsToQuery(query) ?? query.trim();
    final freshness = switch (options?.timeRange) {
      WebSearchTimeRange.day => 'pd',
      WebSearchTimeRange.week => 'pw',
      WebSearchTimeRange.month => 'pm',
      WebSearchTimeRange.year => 'py',
      null => null,
    };
    final uri = endpoint.replace(
      queryParameters: {
        ...endpoint.queryParameters,
        'q': effectiveQuery,
        'count': '${(maxResults ?? 5).clamp(1, 10)}',
        if (freshness != null) 'freshness': freshness,
      },
    );

    final abort = Completer<void>();
    try {
      final request = http.AbortableRequest(
        'GET',
        uri,
        abortTrigger: abort.future,
      )
        ..followRedirects = false
        ..headers['Accept'] = 'application/json'
        ..headers['X-Subscription-Token'] = normalizedApiKey;
      final response = await _sendBoundedRequest(
        resolvedClient,
        request,
        timeout: searchTimeout,
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        return _httpFailureResult(
          query: query,
          provider: WebSearchProviderId.brave.id,
          statusCode: response.statusCode,
        );
      }
      final decoded =
          jsonDecode(utf8.decode(response.bodyBytes, allowMalformed: true));
      if (decoded is! Map<String, dynamic>) {
        return _failureResult(
          query: query,
          provider: WebSearchProviderId.brave.id,
          reason: 'invalid_response',
        );
      }
      final webBlock = decoded['web'];
      final newsBlock = decoded['news'];
      final rawList = options?.topic == WebSearchTopic.news &&
              newsBlock is Map &&
              newsBlock['results'] is List
          ? newsBlock['results']
          : webBlock is Map
              ? webBlock['results']
              : newsBlock is Map
                  ? newsBlock['results']
                  : null;
      if (rawList is! List) {
        return _failureResult(
          query: query,
          provider: WebSearchProviderId.brave.id,
          reason: 'invalid_response',
        );
      }
      final results = rawList
          .whereType<Map>()
          .map((item) => _mapBraveResult(Map<String, dynamic>.from(item)))
          .where((row) =>
              (row['url'] as String).isNotEmpty ||
              (row['title'] as String).isNotEmpty)
          .toList(growable: false);
      return ToolResult(
        toolName: 'web_search',
        status: ToolExecutionStatus.success,
        summary: '已执行联网搜索',
        data: {
          'query': query,
          'provider': WebSearchProviderId.brave.id,
          'results': results,
        },
      );
    } catch (error) {
      return _exceptionResult(
        query: query,
        provider: WebSearchProviderId.brave.id,
        error: error,
        abort: abort,
      );
    }
  };
}

/// Builds a Serper.dev (Google SERP) search adapter (`POST /search` or `/news`).
StructuredProviderWebSearcher buildSerperWebSearcher({
  http.Client? client,
  bool Function()? canStartRequest,
  Duration searchTimeout = const Duration(seconds: 15),
}) {
  final resolvedClient = client ?? http.Client();

  return ({
    required String query,
    String? apiKey,
    String? baseUrl,
    int? maxResults,
    bool includeImages = false,
    WebSearchOptions? options,
  }) async {
    if (canStartRequest?.call() == false) {
      return _cancelledResult(query, WebSearchProviderId.serper.id);
    }
    final normalizedApiKey = apiKey?.trim() ?? '';
    if (normalizedApiKey.isEmpty) {
      return _missingApiKeyResult(query, WebSearchProviderId.serper.id);
    }
    final defaultUrl = options?.topic == WebSearchTopic.news
        ? 'https://google.serper.dev/news'
        : WebSearchProviderId.serper.defaultBaseUrl;
    final endpoint = _resolveEndpoint(baseUrl, defaultUrl);
    if (endpoint == null) {
      return _failureResult(
        query: query,
        provider: WebSearchProviderId.serper.id,
        reason: 'invalid_base_url',
      );
    }

    final effectiveQuery =
        options?.applyDomainOperatorsToQuery(query) ?? query.trim();
    final tbs = switch (options?.timeRange) {
      WebSearchTimeRange.day => 'qdr:d',
      WebSearchTimeRange.week => 'qdr:w',
      WebSearchTimeRange.month => 'qdr:m',
      WebSearchTimeRange.year => 'qdr:y',
      null => null,
    };
    final payload = <String, dynamic>{
      'q': effectiveQuery,
      'num': (maxResults ?? 5).clamp(1, 10),
      if (tbs != null) 'tbs': tbs,
    };

    final abort = Completer<void>();
    try {
      final request = http.AbortableRequest(
        'POST',
        endpoint,
        abortTrigger: abort.future,
      )
        ..followRedirects = false
        ..headers['Content-Type'] = 'application/json'
        ..headers['X-API-KEY'] = normalizedApiKey
        ..body = jsonEncode(payload);
      final response = await _sendBoundedRequest(
        resolvedClient,
        request,
        timeout: searchTimeout,
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        return _httpFailureResult(
          query: query,
          provider: WebSearchProviderId.serper.id,
          statusCode: response.statusCode,
        );
      }
      final decoded =
          jsonDecode(utf8.decode(response.bodyBytes, allowMalformed: true));
      if (decoded is! Map<String, dynamic>) {
        return _failureResult(
          query: query,
          provider: WebSearchProviderId.serper.id,
          reason: 'invalid_response',
        );
      }
      final rawList = options?.topic == WebSearchTopic.news &&
              decoded['news'] is List
          ? decoded['news']
          : decoded['organic'] is List
              ? decoded['organic']
              : decoded['news'];
      if (rawList is! List) {
        return _failureResult(
          query: query,
          provider: WebSearchProviderId.serper.id,
          reason: 'invalid_response',
        );
      }
      final limit = (maxResults ?? 5).clamp(1, 10);
      final results = rawList
          .whereType<Map>()
          .map((item) => _mapSerperResult(Map<String, dynamic>.from(item)))
          .where((row) =>
              (row['url'] as String).isNotEmpty ||
              (row['title'] as String).isNotEmpty)
          .take(limit)
          .toList(growable: false);
      return ToolResult(
        toolName: 'web_search',
        status: ToolExecutionStatus.success,
        summary: '已执行联网搜索',
        data: {
          'query': query,
          'provider': WebSearchProviderId.serper.id,
          'results': results,
        },
      );
    } catch (error) {
      return _exceptionResult(
        query: query,
        provider: WebSearchProviderId.serper.id,
        error: error,
        abort: abort,
      );
    }
  };
}

/// Builds a self-hosted SearXNG meta-search adapter (`GET /search?format=json`).
StructuredProviderWebSearcher buildSearxngWebSearcher({
  http.Client? client,
  bool Function()? canStartRequest,
  Duration searchTimeout = const Duration(seconds: 15),
}) {
  final resolvedClient = client ?? http.Client();

  return ({
    required String query,
    String? apiKey,
    String? baseUrl,
    int? maxResults,
    bool includeImages = false,
    WebSearchOptions? options,
  }) async {
    if (canStartRequest?.call() == false) {
      return _cancelledResult(query, WebSearchProviderId.searxng.id);
    }
    final rawBase = baseUrl?.trim() ?? '';
    if (rawBase.isEmpty) {
      return _failureResult(
        query: query,
        provider: WebSearchProviderId.searxng.id,
        reason: 'missing_base_url',
      );
    }
    final parsedBase = _resolveEndpoint(rawBase, '');
    if (parsedBase == null) {
      return _failureResult(
        query: query,
        provider: WebSearchProviderId.searxng.id,
        reason: 'invalid_base_url',
      );
    }
    // Allow users to enter either instance root (`https://search.example.com`)
    // or full search endpoint (`https://search.example.com/search`).
    final normalizedPath = parsedBase.path.trim();
    final endpoint = normalizedPath.isEmpty || normalizedPath == '/'
        ? parsedBase.replace(path: '/search')
        : parsedBase;

    final effectiveQuery =
        options?.applyDomainOperatorsToQuery(query) ?? query.trim();
    final categories = switch (options?.topic) {
      WebSearchTopic.news => 'news',
      WebSearchTopic.academic => 'science',
      WebSearchTopic.code => 'it',
      WebSearchTopic.general || null => null,
    };
    final uri = endpoint.replace(
      queryParameters: {
        ...endpoint.queryParameters,
        'q': effectiveQuery,
        'format': 'json',
        if (categories != null) 'categories': categories,
        if (options?.timeRange != null)
          'time_range': options!.timeRange!.wireValue,
      },
    );

    final abort = Completer<void>();
    try {
      final request = http.AbortableRequest(
        'GET',
        uri,
        abortTrigger: abort.future,
      )
        ..followRedirects = false
        ..headers['Accept'] = 'application/json';
      final token = apiKey?.trim() ?? '';
      if (token.isNotEmpty) {
        request.headers['Authorization'] = 'Bearer $token';
      }
      final response = await _sendBoundedRequest(
        resolvedClient,
        request,
        timeout: searchTimeout,
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        return _httpFailureResult(
          query: query,
          provider: WebSearchProviderId.searxng.id,
          statusCode: response.statusCode,
        );
      }
      final decoded =
          jsonDecode(utf8.decode(response.bodyBytes, allowMalformed: true));
      final rawResults =
          decoded is Map<String, dynamic> ? decoded['results'] : null;
      if (decoded is! Map<String, dynamic> || rawResults is! List) {
        return _failureResult(
          query: query,
          provider: WebSearchProviderId.searxng.id,
          reason: 'invalid_response',
        );
      }
      final limit = (maxResults ?? 5).clamp(1, 10);
      final results = rawResults
          .whereType<Map>()
          .map((item) => _mapSearxngResult(Map<String, dynamic>.from(item)))
          .where((row) =>
              (row['url'] as String).isNotEmpty ||
              (row['title'] as String).isNotEmpty)
          .take(limit)
          .toList(growable: false);
      return ToolResult(
        toolName: 'web_search',
        status: ToolExecutionStatus.success,
        summary: '已执行联网搜索',
        data: {
          'query': query,
          'provider': WebSearchProviderId.searxng.id,
          'results': results,
        },
      );
    } catch (error) {
      return _exceptionResult(
        query: query,
        provider: WebSearchProviderId.searxng.id,
        error: error,
        abort: abort,
      );
    }
  };
}

/// Builds a zero-key OpenAlex academic paper search adapter (`GET /works`).
StructuredProviderWebSearcher buildOpenAlexWebSearcher({
  http.Client? client,
  bool Function()? canStartRequest,
  Duration searchTimeout = const Duration(seconds: 15),
  DateTime Function()? nowProvider,
}) {
  final resolvedClient = client ?? http.Client();
  final now = nowProvider ?? DateTime.now;

  return ({
    required String query,
    String? apiKey,
    String? baseUrl,
    int? maxResults,
    bool includeImages = false,
    WebSearchOptions? options,
  }) async {
    if (canStartRequest?.call() == false) {
      return _cancelledResult(query, WebSearchProviderId.openalex.id);
    }
    final endpoint = _resolveEndpoint(
      baseUrl,
      WebSearchProviderId.openalex.defaultBaseUrl,
    );
    if (endpoint == null) {
      return _failureResult(
        query: query,
        provider: WebSearchProviderId.openalex.id,
        reason: 'invalid_base_url',
      );
    }

    final queryParams = <String, String>{
      ...endpoint.queryParameters,
      'search': query.trim(),
      'per-page': '${(maxResults ?? 5).clamp(1, 10)}',
    };
    if (options?.timeRange case final range?) {
      final since = now().toUtc().subtract(range.lookback);
      final date =
          '${since.year.toString().padLeft(4, '0')}-${since.month.toString().padLeft(2, '0')}-${since.day.toString().padLeft(2, '0')}';
      queryParams['filter'] = 'from_publication_date:$date';
    }
    final uri = endpoint.replace(queryParameters: queryParams);

    final abort = Completer<void>();
    try {
      final request = http.AbortableRequest(
        'GET',
        uri,
        abortTrigger: abort.future,
      )
        ..headers['Accept'] = 'application/json'
        ..headers['User-Agent'] = 'FlutterAIChat/1.0 (OpenAlex academic search)';
      final response = await _sendBoundedRequest(
        resolvedClient,
        request,
        timeout: searchTimeout,
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        return _httpFailureResult(
          query: query,
          provider: WebSearchProviderId.openalex.id,
          statusCode: response.statusCode,
        );
      }
      final decoded =
          jsonDecode(utf8.decode(response.bodyBytes, allowMalformed: true));
      final rawResults =
          decoded is Map<String, dynamic> ? decoded['results'] : null;
      if (decoded is! Map<String, dynamic> || rawResults is! List) {
        return _failureResult(
          query: query,
          provider: WebSearchProviderId.openalex.id,
          reason: 'invalid_response',
        );
      }
      final results = rawResults
          .whereType<Map>()
          .map((item) => _mapOpenAlexWork(Map<String, dynamic>.from(item)))
          .where((row) =>
              (row['url'] as String).isNotEmpty ||
              (row['title'] as String).isNotEmpty)
          .toList(growable: false);
      return ToolResult(
        toolName: 'web_search',
        status: ToolExecutionStatus.success,
        summary: '已执行联网搜索',
        data: {
          'query': query,
          'provider': WebSearchProviderId.openalex.id,
          'results': results,
        },
      );
    } catch (error) {
      return _exceptionResult(
        query: query,
        provider: WebSearchProviderId.openalex.id,
        error: error,
        abort: abort,
      );
    }
  };
}

/// Builds a zero-key Wikimedia Commons photo search adapter returning described
/// public HTTPS images compatible with `image_search`.
StructuredProviderWebSearcher buildWikimediaImageSearcher({
  http.Client? client,
  bool Function()? canStartRequest,
  Duration imageSearchTimeout = const Duration(seconds: 20),
}) {
  final resolvedClient = client ?? http.Client();

  return ({
    required String query,
    String? apiKey,
    String? baseUrl,
    int? maxResults,
    bool includeImages = true,
    WebSearchOptions? options,
  }) async {
    if (canStartRequest?.call() == false) {
      return _cancelledResult(query, WebSearchProviderId.wikimedia.id);
    }
    final endpoint = _resolveEndpoint(
      baseUrl,
      WebSearchProviderId.wikimedia.defaultBaseUrl,
    );
    if (endpoint == null) {
      return _failureResult(
        query: query,
        provider: WebSearchProviderId.wikimedia.id,
        reason: 'invalid_base_url',
      );
    }
    final uri = endpoint.replace(
      queryParameters: {
        ...endpoint.queryParameters,
        'action': 'query',
        'generator': 'search',
        'gsrnamespace': '6',
        'gsrsearch': query.trim(),
        'gsrlimit': '8',
        'prop': 'imageinfo',
        'iiprop': 'url|extmetadata|mime',
        'iiurlwidth': '1280',
        'format': 'json',
        'origin': '*',
      },
    );

    final abort = Completer<void>();
    try {
      final request = http.AbortableRequest(
        'GET',
        uri,
        abortTrigger: abort.future,
      )
        ..headers['Accept'] = 'application/json'
        ..headers['User-Agent'] = 'FlutterAIChat/1.0 (Wikimedia Commons search)';
      final response = await _sendBoundedRequest(
        resolvedClient,
        request,
        timeout: imageSearchTimeout,
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        return _httpFailureResult(
          query: query,
          provider: WebSearchProviderId.wikimedia.id,
          statusCode: response.statusCode,
        );
      }
      final decoded =
          jsonDecode(utf8.decode(response.bodyBytes, allowMalformed: true));
      if (decoded is! Map<String, dynamic>) {
        return _failureResult(
          query: query,
          provider: WebSearchProviderId.wikimedia.id,
          reason: 'invalid_response',
        );
      }
      final queryBlock = decoded['query'];
      final pages = queryBlock is Map ? queryBlock['pages'] : null;
      final candidates = <Map<String, String>>[];
      if (pages is Map) {
        final entries = pages.values.whereType<Map>().toList()
          ..sort((a, b) {
            final indexA = a['index'] is int ? a['index'] as int : 9999;
            final indexB = b['index'] is int ? b['index'] as int : 9999;
            return indexA.compareTo(indexB);
          });
        for (final page in entries) {
          final imageInfos = page['imageinfo'];
          if (imageInfos is! List || imageInfos.isEmpty) continue;
          final info = imageInfos.first;
          if (info is! Map) continue;
          final mime = (info['mime'] as String? ?? '').toLowerCase();
          if (!const {'image/jpeg', 'image/png', 'image/webp'}.contains(mime)) {
            continue;
          }
          final url =
              (info['thumburl'] as String? ?? info['url'] as String? ?? '')
                  .trim();
          if (url.isEmpty) continue;
          final meta = info['extmetadata'];
          final description = _extractWikimediaDescription(
            meta is Map ? meta : null,
            page['title'] as String?,
          );
          if (description.isEmpty) continue;
          candidates.add({'url': url, 'description': description});
        }
      }
      return ToolResult(
        toolName: 'web_search',
        status: ToolExecutionStatus.success,
        summary: '已执行联网搜索',
        data: {
          'query': query,
          'provider': WebSearchProviderId.wikimedia.id,
          'images': normalizeWebSearchImages(candidates),
        },
      );
    } catch (error) {
      return _exceptionResult(
        query: query,
        provider: WebSearchProviderId.wikimedia.id,
        error: error,
        abort: abort,
      );
    }
  };
}

Map<String, dynamic> _mapExaResult(Map<String, dynamic> item) {
  final url = (item['url'] as String? ?? '').trim();
  final title = (item['title'] as String? ?? url).trim();
  final snippet = _extractExaSnippet(item);
  final score = item['score'];
  final publishedDate = _normalizeText(
    item['publishedDate'] ?? item['published_date'],
  );
  return {
    'title': title.isEmpty ? url : title,
    'url': url,
    'snippet': snippet,
    'source': _extractHost(url),
    if (score is num) 'score': score,
    if (publishedDate != null) 'publishedDate': publishedDate,
  };
}

String _extractExaSnippet(Map<String, dynamic> item) {
  final highlights = item['highlights'];
  if (highlights is List) {
    final joined = highlights
        .whereType<String>()
        .map((s) => s.replaceAll(RegExp(r'\s+'), ' ').trim())
        .where((s) => s.isNotEmpty)
        .join(' ... ');
    if (joined.isNotEmpty) return _trimExcerpt(joined, 700);
  }
  final summary = _normalizeText(item['summary']);
  if (summary != null) return _trimExcerpt(summary, 700);
  final text = _normalizeText(item['text']);
  if (text != null) return _trimExcerpt(text, 700);
  return '';
}

Map<String, dynamic> _mapBraveResult(Map<String, dynamic> item) {
  final url = (item['url'] as String? ?? '').trim();
  final title = (item['title'] as String? ?? url).trim();
  final extraSnippets = item['extra_snippets'];
  final description = _normalizeText(item['description']);
  final snippetParts = <String>[
    if (description != null) description,
    if (extraSnippets is List)
      ...extraSnippets
          .whereType<String>()
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .take(2),
  ];
  final publishedDate = _normalizeText(item['page_age'] ?? item['age']);
  return {
    'title': title.isEmpty ? url : title,
    'url': url,
    'snippet': _trimExcerpt(snippetParts.join(' '), 700),
    'source': _extractHost(url),
    if (publishedDate != null) 'publishedDate': publishedDate,
  };
}

Map<String, dynamic> _mapSerperResult(Map<String, dynamic> item) {
  final url = (item['link'] as String? ?? item['url'] as String? ?? '').trim();
  final title = (item['title'] as String? ?? url).trim();
  final snippet = (item['snippet'] as String? ?? '').trim();
  final publishedDate = _normalizeText(item['date']);
  return {
    'title': title.isEmpty ? url : title,
    'url': url,
    'snippet': _trimExcerpt(snippet, 700),
    'source': _extractHost(url),
    if (publishedDate != null) 'publishedDate': publishedDate,
  };
}

Map<String, dynamic> _mapSearxngResult(Map<String, dynamic> item) {
  final url = (item['url'] as String? ?? '').trim();
  final title = (item['title'] as String? ?? url).trim();
  final snippet = (item['content'] as String? ?? '').trim();
  final score = item['score'];
  final publishedDate = _normalizeText(
    item['publishedDate'] ?? item['pubdate'],
  );
  return {
    'title': title.isEmpty ? url : title,
    'url': url,
    'snippet': _trimExcerpt(snippet, 700),
    'source': _extractHost(url),
    if (score is num) 'score': score,
    if (publishedDate != null) 'publishedDate': publishedDate,
  };
}

Map<String, dynamic> _mapOpenAlexWork(Map<String, dynamic> item) {
  final primaryLocation = item['primary_location'];
  final landingUrl = primaryLocation is Map
      ? _normalizeText(primaryLocation['landing_page_url'])
      : null;
  final doi = _normalizeText(item['doi']);
  final openAlexId = _normalizeText(item['id']);
  final url = landingUrl ?? doi ?? openAlexId ?? '';
  final title = _normalizeText(item['display_name'] ?? item['title']) ?? url;
  final publishedDate = _normalizeText(item['publication_date']) ??
      (item['publication_year'] is int
          ? '${item['publication_year']}'
          : null);

  final metaParts = <String>[];
  final authorships = item['authorships'];
  if (authorships is List && authorships.isNotEmpty) {
    final names = <String>[];
    for (final entry in authorships.whereType<Map>().take(3)) {
      final author = entry['author'];
      final name =
          author is Map ? _normalizeText(author['display_name']) : null;
      if (name != null) names.add(name);
    }
    if (names.isNotEmpty) {
      metaParts.add(
        authorships.length > 3 ? '${names.join(', ')} et al.' : names.join(', '),
      );
    }
  }
  final sourceMap =
      primaryLocation is Map ? primaryLocation['source'] : null;
  final venue =
      sourceMap is Map ? _normalizeText(sourceMap['display_name']) : null;
  if (venue != null) metaParts.add(venue);
  final citedBy = item['cited_by_count'];
  if (citedBy is int && citedBy > 0) {
    metaParts.add('Citations: $citedBy');
  }
  final abstractText = _reconstructOpenAlexAbstract(
    item['abstract_inverted_index'],
  );
  final snippet = [
    if (metaParts.isNotEmpty) metaParts.join(' · '),
    if (abstractText.isNotEmpty) abstractText,
  ].join(' — ');

  return {
    'title': title,
    'url': url,
    'snippet': _trimExcerpt(snippet, 700),
    'source': _extractHost(url),
    if (publishedDate != null) 'publishedDate': publishedDate,
  };
}

String _reconstructOpenAlexAbstract(Object? invertedIndex) {
  if (invertedIndex is! Map || invertedIndex.isEmpty) return '';
  final positions = <int, String>{};
  for (final entry in invertedIndex.entries) {
    final word = entry.key;
    final indices = entry.value;
    if (word is! String || indices is! List) continue;
    for (final idx in indices) {
      if (idx is int && idx >= 0 && idx < 400) {
        positions[idx] = word;
      }
    }
  }
  if (positions.isEmpty) return '';
  final sortedKeys = positions.keys.toList()..sort();
  return sortedKeys.map((i) => positions[i]!).join(' ');
}

String _extractWikimediaDescription(Map? extmetadata, String? fileTitle) {
  String cleanHtml(String raw) {
    final stripped = raw
        .replaceAll(RegExp(r'<[^>]+>'), ' ')
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&apos;', "'")
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>');
    final decodedNumeric = stripped.replaceAllMapped(
      RegExp(r'&#(?:x([0-9a-fA-F]+)|(\d+));'),
      (match) {
        final hex = match.group(1);
        final dec = match.group(2);
        final codePoint =
            hex != null ? int.tryParse(hex, radix: 16) : int.tryParse(dec!);
        if (codePoint == null ||
            codePoint < 0x20 ||
            codePoint > 0x10FFFF ||
            (codePoint >= 0xD800 && codePoint <= 0xDFFF)) {
          return ' ';
        }
        return String.fromCharCode(codePoint);
      },
    );
    return decodedNumeric
        .replaceAll('&amp;', '&')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  for (final field in const ['ImageDescription', 'ObjectName']) {
    final entry = extmetadata?[field];
    final value = entry is Map ? entry['value'] : null;
    if (value is String) {
      final cleaned = cleanHtml(value);
      if (cleaned.isNotEmpty) return cleaned;
    }
  }
  if (fileTitle != null && fileTitle.trim().isNotEmpty) {
    var name = fileTitle.trim();
    if (name.startsWith('File:')) name = name.substring(5);
    name = name.replaceAll(RegExp(r'\.[a-zA-Z0-9]+$'), '');
    name = name.replaceAll('_', ' ').trim();
    if (name.isNotEmpty) return name;
  }
  return '';
}

Uri? _resolveEndpoint(String? customBaseUrl, String defaultBaseUrl) {
  final raw = (customBaseUrl?.trim().isNotEmpty ?? false)
      ? customBaseUrl!.trim()
      : defaultBaseUrl;
  final uri = Uri.tryParse(raw);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.trim().isEmpty) {
    return null;
  }
  return uri;
}

String _extractHost(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null || uri.host.trim().isEmpty) return '';
  return uri.host.trim();
}

String? _normalizeText(Object? value) {
  if (value is! String) return null;
  final trimmed = value.replaceAll(RegExp(r'\s+'), ' ').trim();
  return trimmed.isEmpty ? null : trimmed;
}

String _trimExcerpt(String value, int maxRunes) {
  final normalized = value.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (normalized.length <= maxRunes) return normalized;
  final truncated = String.fromCharCodes(normalized.runes.take(maxRunes));
  return truncated.length < normalized.length ? '$truncated...' : truncated;
}

ToolResult _cancelledResult(String query, String provider) => ToolResult(
      toolName: 'web_search',
      status: ToolExecutionStatus.failure,
      summary: '联网搜索已取消',
      data: {
        'query': query,
        'provider': provider,
        'reason': 'tool_cancelled',
      },
      errorMessage: 'tool_cancelled',
    );

ToolResult _missingApiKeyResult(String query, String provider) => ToolResult(
      toolName: 'web_search',
      status: ToolExecutionStatus.failure,
      summary: '联网搜索失败',
      data: {
        'query': query,
        'provider': provider,
        'reason': 'missing_api_key',
      },
      errorMessage: 'missing_api_key',
    );

ToolResult _httpFailureResult({
  required String query,
  required String provider,
  required int statusCode,
}) =>
    _failureResult(
      query: query,
      provider: provider,
      reason: 'http_$statusCode',
    );

ToolResult _failureResult({
  required String query,
  required String provider,
  required String reason,
}) =>
    ToolResult(
      toolName: 'web_search',
      status: ToolExecutionStatus.failure,
      summary: '联网搜索失败',
      data: {
        'query': query,
        'provider': provider,
        'reason': reason,
      },
      errorMessage: reason,
    );

Future<http.Response> _sendBoundedRequest(
  http.Client client,
  http.BaseRequest request, {
  required Duration timeout,
  int maxBytes = _maxSearchResponseBytes,
}) async {
  return (() async {
    final streamed = await client.send(request);
    final builder = BytesBuilder(copy: false);
    await for (final chunk in streamed.stream) {
      if (builder.length + chunk.length > maxBytes) {
        throw const FormatException('Search response exceeded size limit');
      }
      builder.add(chunk);
    }
    return http.Response.bytes(
      builder.takeBytes(),
      streamed.statusCode,
      request: streamed.request,
      headers: streamed.headers,
      isRedirect: streamed.isRedirect,
      persistentConnection: streamed.persistentConnection,
      reasonPhrase: streamed.reasonPhrase,
    );
  })()
      .timeout(timeout);
}

ToolResult _exceptionResult({
  required String query,
  required String provider,
  required Object error,
  required Completer<void> abort,
}) {
  final timedOut = error is TimeoutException;
  if (timedOut && !abort.isCompleted) abort.complete();
  final reason = timedOut
      ? 'search_timeout'
      : error is FormatException
          ? 'invalid_response'
          : 'network_error';
  return ToolResult(
    toolName: 'web_search',
    status: ToolExecutionStatus.failure,
    summary: timedOut ? '联网搜索超时' : '联网搜索失败',
    data: {
      'query': query,
      'provider': provider,
      'reason': reason,
    },
    errorMessage: reason,
  );
}
