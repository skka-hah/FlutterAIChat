import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/services/tool_executor.dart';

/// Frozen search hit returned by [WebFixtureReplay].
class WebSearchFixtureHit {
  const WebSearchFixtureHit({
    required this.title,
    required this.url,
    required this.snippet,
    this.publishedDate,
  });

  final String title;
  final String url;
  final String snippet;
  final String? publishedDate;

  Map<String, dynamic> toJson() => {
        'title': title,
        'url': url,
        'snippet': snippet,
        if (publishedDate != null) 'publishedDate': publishedDate,
      };

  factory WebSearchFixtureHit.fromJson(Map<String, dynamic> json) =>
      WebSearchFixtureHit(
        title: json['title'] as String? ?? '',
        url: json['url'] as String? ?? '',
        snippet: json['snippet'] as String? ?? '',
        publishedDate: json['publishedDate'] as String?,
      );
}

/// Frozen webpage snapshot returned by [WebFixtureReplay].
class WebpageFixtureSnapshot {
  const WebpageFixtureSnapshot({
    required this.url,
    required this.title,
    required this.content,
    this.finalUrl,
    this.iconUrl,
  });

  final String url;
  final String title;
  final String content;
  final String? finalUrl;
  final String? iconUrl;

  Map<String, dynamic> toJson() => {
        'url': url,
        'title': title,
        'content': content,
        if (finalUrl != null) 'finalUrl': finalUrl,
        if (iconUrl != null) 'iconUrl': iconUrl,
      };

  factory WebpageFixtureSnapshot.fromJson(Map<String, dynamic> json) =>
      WebpageFixtureSnapshot(
        url: json['url'] as String? ?? '',
        title: json['title'] as String? ?? '',
        content: json['content'] as String? ?? '',
        finalUrl: json['finalUrl'] as String?,
        iconUrl: json['iconUrl'] as String?,
      );
}

/// Deterministic record-and-replay fixture layer for `web_search` and
/// `fetch_webpage`, keeping live-model and offline evaluations reproducible.
class WebFixtureReplay {
  WebFixtureReplay({
    Map<String, List<WebSearchFixtureHit>>? searchByQuery,
    Map<String, WebpageFixtureSnapshot>? pagesByUrl,
    WebSearcher? liveSearchFallback,
    WebpageFetcher? liveFetchFallback,
  })  : _searchByQuery = {
          for (final entry
              in (searchByQuery ?? const <String, List<WebSearchFixtureHit>>{})
                  .entries)
            _normalizeQuery(entry.key): List<WebSearchFixtureHit>.of(
              entry.value,
            ),
        },
        _pagesByUrl = {
          for (final entry
              in (pagesByUrl ?? const <String, WebpageFixtureSnapshot>{})
                  .entries)
            _normalizeUrl(entry.key): entry.value,
        },
        _liveSearchFallback = liveSearchFallback,
        _liveFetchFallback = liveFetchFallback;

  final Map<String, List<WebSearchFixtureHit>> _searchByQuery;
  final Map<String, WebpageFixtureSnapshot> _pagesByUrl;
  final WebSearcher? _liveSearchFallback;
  final WebpageFetcher? _liveFetchFallback;

  int searchCalls = 0;
  int fetchCalls = 0;
  final List<String> observedQueries = <String>[];
  final List<String> observedUrls = <String>[];

  factory WebFixtureReplay.fromJson(
    Map<String, dynamic> json, {
    WebSearcher? liveSearchFallback,
    WebpageFetcher? liveFetchFallback,
  }) {
    final rawSearches = json['searches'] as Map<String, dynamic>? ?? const {};
    final rawPages = json['pages'] as Map<String, dynamic>? ?? const {};
    return WebFixtureReplay(
      searchByQuery: {
        for (final entry in rawSearches.entries)
          entry.key: (entry.value as List)
              .whereType<Map>()
              .map((item) =>
                  WebSearchFixtureHit.fromJson(Map<String, dynamic>.from(item)))
              .toList(growable: false),
      },
      pagesByUrl: {
        for (final entry in rawPages.entries)
          entry.key: WebpageFixtureSnapshot.fromJson(
            Map<String, dynamic>.from(entry.value as Map),
          ),
      },
      liveSearchFallback: liveSearchFallback,
      liveFetchFallback: liveFetchFallback,
    );
  }

  static Future<WebFixtureReplay> loadFromFile(
    String filePath, {
    WebSearcher? liveSearchFallback,
    WebpageFetcher? liveFetchFallback,
  }) async {
    final raw = await File(filePath).readAsString();
    return WebFixtureReplay.fromJson(
      jsonDecode(raw) as Map<String, dynamic>,
      liveSearchFallback: liveSearchFallback,
      liveFetchFallback: liveFetchFallback,
    );
  }

  Future<ToolResult> search({
    required String query,
    int? maxResults,
    bool includeImages = false,
    WebSearchOptions? options,
  }) async {
    searchCalls += 1;
    observedQueries.add(query);
    final normalized = _normalizeQuery(query);
    final matched = _matchSearch(normalized);
    if (matched != null) {
      final limit = (maxResults ?? 5).clamp(1, 10);
      final sliced = matched.take(limit).toList(growable: false);
      return ToolResult(
        toolName: 'web_search',
        status: ToolExecutionStatus.success,
        summary: '已从快照返回 ${sliced.length} 条搜索结果',
        data: {
          'query': query,
          'provider': 'fixture_replay',
          'results': [for (final hit in sliced) hit.toJson()],
        },
      );
    }

    final fallback = _liveSearchFallback;
    if (fallback == null) {
      return ToolResult(
        toolName: 'web_search',
        status: ToolExecutionStatus.success,
        summary: '快照未命中搜索词',
        data: {
          'query': query,
          'provider': 'fixture_replay',
          'results': const <Map<String, dynamic>>[],
        },
      );
    }

    final liveResult = await fallback(
      query: query,
      maxResults: maxResults,
      includeImages: includeImages,
      options: options,
    );
    if (liveResult.status == ToolExecutionStatus.success &&
        liveResult.data['results'] is List) {
      final hits = (liveResult.data['results'] as List)
          .whereType<Map>()
          .map((item) =>
              WebSearchFixtureHit.fromJson(Map<String, dynamic>.from(item)))
          .toList(growable: false);
      _searchByQuery[normalized] = hits;
    }
    return liveResult;
  }

  Future<ToolResult> fetch({
    required int groupId,
    required String url,
    required String prompt,
    LLMConfig? sideRuntimeConfigOverride,
  }) async {
    fetchCalls += 1;
    observedUrls.add(url);
    final normalized = _normalizeUrl(url);
    final page = _pagesByUrl[normalized];
    if (page != null) {
      return ToolResult(
        toolName: 'fetch_webpage',
        status: ToolExecutionStatus.success,
        summary: '已从快照读取网页：${page.title}',
        data: {
          'url': page.url,
          'finalUrl': page.finalUrl ?? page.url,
          'title': page.title,
          if (page.iconUrl != null) 'iconUrl': page.iconUrl,
          'processedContent': page.content,
          'mode': 'fixture_replay',
        },
      );
    }

    final fallback = _liveFetchFallback;
    if (fallback == null) {
      return ToolResult(
        toolName: 'fetch_webpage',
        status: ToolExecutionStatus.failure,
        summary: '快照中未收录该网页',
        errorMessage: 'fixture_page_not_found',
        data: {'url': url},
      );
    }

    final liveResult = await fallback(
      groupId: groupId,
      url: url,
      prompt: prompt,
      sideRuntimeConfigOverride: sideRuntimeConfigOverride,
    );
    if (liveResult.status == ToolExecutionStatus.success) {
      final text = liveResult.data['processedContent'] as String? ?? '';
      if (text.trim().isNotEmpty) {
        _pagesByUrl[normalized] = WebpageFixtureSnapshot(
          url: url,
          finalUrl: liveResult.data['finalUrl'] as String? ?? url,
          title: liveResult.data['title'] as String? ?? url,
          iconUrl: liveResult.data['iconUrl'] as String?,
          content: text,
        );
      }
    }
    return liveResult;
  }

  Map<String, dynamic> toJson() => {
        'searches': {
          for (final entry in _searchByQuery.entries)
            entry.key: [for (final hit in entry.value) hit.toJson()],
        },
        'pages': {
          for (final entry in _pagesByUrl.entries)
            entry.key: entry.value.toJson(),
        },
      };

  Future<void> saveToFile(String filePath) async {
    final file = File(filePath);
    await file.parent.create(recursive: true);
    const encoder = JsonEncoder.withIndent('  ');
    await file.writeAsString('${encoder.convert(toJson())}\n');
  }

  List<WebSearchFixtureHit>? _matchSearch(String normalizedQuery) {
    final exact = _searchByQuery[normalizedQuery];
    if (exact != null) return exact;
    final queryTokens = _tokenize(normalizedQuery);
    if (queryTokens.isEmpty) return null;
    List<WebSearchFixtureHit>? bestHits;
    var bestScore = 0.0;
    for (final entry in _searchByQuery.entries) {
      final keyTokens = _tokenize(entry.key);
      if (keyTokens.isEmpty) continue;
      final overlap = queryTokens.intersection(keyTokens).length;
      if (overlap == 0) continue;
      final score = overlap / keyTokens.length;
      if (score > bestScore) {
        bestScore = score;
        bestHits = entry.value;
      }
    }
    return bestScore >= 0.5 ? bestHits : null;
  }

  static String _normalizeQuery(String query) =>
      query.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

  static Set<String> _tokenize(String normalized) => normalized
      .split(RegExp(r'[^a-z0-9\u4e00-\u9fff]+'))
      .where((token) => token.isNotEmpty)
      .toSet();

  static String _normalizeUrl(String raw) {
    final uri = Uri.tryParse(raw.trim());
    if (uri == null) return raw.trim();
    final path = uri.path.isEmpty ? '/' : uri.path;
    return uri
        .replace(
          scheme: uri.scheme.toLowerCase(),
          host: uri.host.toLowerCase(),
          path: path,
        )
        .removeFragment()
        .toString();
  }
}
