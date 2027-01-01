import 'dart:async';

import 'package:http/http.dart' as http;

import '../models/llm/llm_config.dart';
import '../models/tool/tool_definition.dart';
import '../models/tool/tool_policy.dart';
import '../models/tool/tool_result.dart';
import '../repositories/app_settings_repository.dart';
import '../tools/core/tool_execution_context.dart';
import '../tools/core/tool_handler.dart';
import '../tools/handlers/fetch_webpage_tool_handler.dart';
import '../tools/handlers/web_search_tool_handler.dart';
import 'default_tool_adapters.dart';
import 'tool_policy_service.dart';
import 'tool_result_context_projector.dart';
import 'web_search/web_search_config_resolver.dart';
import 'web_search/web_search_router.dart';
import 'web_search/web_search_types.dart';
import 'web_search_images.dart';

/// Read-only search and page tools scoped to one recommendation attempt.
class ModelRecommendationWebTools {
  ModelRecommendationWebTools({
    required AppSettingsRepository repository,
    required http.Client client,
    required Duration requestTimeout,
    Duration? timeLimit,
    int? maxSearches,
    int? maxPagesRead,
    bool Function()? shouldContinue,
  })  : _repository = repository,
        _client = client,
        _requestTimeout = requestTimeout,
        _timeLimit = timeLimit,
        _maxSearches = maxSearches,
        _maxPagesRead = maxPagesRead,
        _shouldContinue = shouldContinue,
        _policy = ToolPolicyService(repository: repository) {
    if (requestTimeout <= Duration.zero) {
      throw ArgumentError.value(requestTimeout, 'requestTimeout');
    }
    if (timeLimit != null && timeLimit <= Duration.zero ||
        maxSearches != null && maxSearches < 0 ||
        maxPagesRead != null && maxPagesRead < 0) {
      throw ArgumentError('Invalid recommendation web budget');
    }
  }

  final AppSettingsRepository _repository;
  final http.Client _client;
  final Duration _requestTimeout;
  final Duration? _timeLimit;
  final int? _maxSearches;
  final int? _maxPagesRead;
  final bool Function()? _shouldContinue;
  final ToolPolicyService _policy;
  final _elapsed = Stopwatch()..start();
  final _candidates = <Uri>{};
  final _evidence = <String, Map<String, Object?>>{};
  var _searches = 0;
  var _pagesRead = 0;
  var _budgetReached = false;

  late final _searchHandler = _RecommendationSearchHandler(
    webSearcher: _searchFromTool,
    admit: _admitSearchHits,
  );
  late final _pageHandler = FetchWebpageToolHandler(
    webpageFetcher: _readFromTool,
  );

  /// Read-only tools for registration in the turn harness.
  List<ToolHandler> get handlers => List.unmodifiable([
        _searchHandler,
        _pageHandler,
      ]);

  /// Search queries dispatched to the configured web provider.
  int get searches => _searches;

  /// Page reads that dispatched an initial HTTP request.
  int get pagesRead => _pagesRead;

  /// Whether the tool budget stopped or declined a lookup.
  bool get budgetReached => _budgetReached;

  /// Successfully read, bounded excerpts keyed by the issued evidence ID.
  Map<String, Map<String, Object?>> get evidenceById =>
      Map.unmodifiable(_evidence);

  Future<ToolResult> _search(
    String query, {
    int? maxResults,
    WebSearchOptions? options,
  }) =>
      _run('searchFailed', (window) async {
        if (query.trim().isEmpty || query.length > 300) {
          throw const _WebUnavailable('invalidSearchQuery');
        }
        final config = await _repository.getAdditionalConfig();
        window.requireRemaining();
        final resolved = const WebSearchConfigResolver().resolve(config);
        if (!resolved.hasConfiguredGeneralSearch) {
          throw const _WebUnavailable('searchNotConfigured');
        }

        await _requireAutoRun(_searchHandler.definition, window);
        final transport = _SearchTransport(_client, window, _countSearch);
        final router = WebSearchRouter(
          loadAdditionalConfig: () async => config,
          client: transport,
          searchTimeout: window.requireRemaining(),
        );
        final ToolResult result;
        try {
          result = await router.search(
            query: query,
            maxResults: maxResults,
            options: options,
            bypassCache: true,
          );
        } finally {
          router.close();
        }
        window.requireRemaining();
        if (transport.admissionFailure case final error?) throw error;
        _checkResult(result);
        final raw = result.data['results'];
        final hits = <Map<String, dynamic>>[];
        final seen = <Uri>{};
        if (raw is List) {
          for (final row in raw.whereType<Map>()) {
            final url = _publicUrl(row['url']);
            if (url == null || !seen.add(url)) continue;
            hits.add({
              'url': url.toString(),
              'title': _excerpt(_text(row['title']) ?? url.host, 200),
              if (_text(row['snippet']) case final snippet?)
                'snippet': _excerpt(snippet, 480),
            });
            if (hits.length >= (maxResults ?? 5)) break;
          }
        }
        final providerId =
            _text(result.data['provider']) ?? resolved.primaryProvider.id;
        return ToolResult(
          toolName: 'web_search',
          status: ToolExecutionStatus.success,
          data: {'query': query, 'provider': providerId, 'results': hits},
        );
      });

  void _admitSearchHits(ToolResult result) {
    final raw = result.data['results'];
    if (result.status != ToolExecutionStatus.success || raw is! List) {
      return;
    }
    _candidates.addAll([
      for (final row in raw.whereType<Map>())
        if (_publicUrl(row['url']) case final url?) url,
    ]);
  }

  Future<ToolResult> _searchFromTool({
    required String query,
    int? maxResults,
    bool includeImages = false,
    WebSearchOptions? options,
  }) =>
      _asTool(
        'web_search',
        () => _search(query, maxResults: maxResults, options: options),
      );

  Future<({Uri url, String title, String content})?> _read(
    Uri url, {
    required int groupId,
  }) =>
      _run('readFailed', (window) async {
        final candidate = _publicUrl(url.toString());
        if (candidate == null || !_candidates.contains(candidate)) {
          throw const _WebUnavailable('notSearchCandidate');
        }
        final transport = _PageTransport(
          _client,
          window: window,
          authorize: () => _requireAutoRun(_pageHandler.definition, window),
          onStart: _countPageRead,
        );
        final fetch = buildDefaultWebpageFetcher(
          client: transport,
          downloadTimeout: window.requireRemaining(),
        );
        // Direct reads request a readable excerpt and make no model call.
        final result = await fetch(
            groupId: groupId, url: candidate.toString(), prompt: '');
        window.requireRemaining();
        if (transport.admissionFailure case final error?) throw error;
        _checkResult(result);
        final finalUrl = _publicUrl(result.data['finalUrl']);
        final content = _text(result.data['processedContent']);
        if (finalUrl == null || content == null) return null;
        return (
          url: finalUrl,
          title: _text(result.data['title']) ?? finalUrl.host,
          content: String.fromCharCodes(
            content.runes.take(
              ToolResultContextProjector.readablePageRuneLimit,
            ),
          ),
        );
      });

  Future<ToolResult> _readFromTool({
    required int groupId,
    required String url,
    required String prompt,
    LLMConfig? sideRuntimeConfigOverride,
  }) =>
      _asTool('fetch_webpage', () async {
        final candidate = _publicUrl(url);
        if (candidate == null) {
          throw const _WebUnavailable('notSearchCandidate');
        }
        final page = await _read(candidate, groupId: groupId);
        if (page == null) throw const _WebUnavailable('emptyEvidence');
        _checkAttempt();

        final evidenceId = 'web-${_evidence.length + 1}';
        final lead = 'Evidence ID: $evidenceId\n';
        final content = _excerpt(
          page.content,
          ToolResultContextProjector.readablePageRuneLimit - lead.length,
        );
        final title = _excerpt(page.title, 200);
        final finalUrl = page.url.toString();
        _evidence[evidenceId] = Map.unmodifiable({
          'id': evidenceId,
          'url': finalUrl,
          'title': title,
          'content': content,
          'checkedAt': DateTime.now().toUtc().toIso8601String(),
        });
        return ToolResult(
          toolName: 'fetch_webpage',
          status: ToolExecutionStatus.success,
          data: {
            'url': candidate.toString(),
            'finalUrl': finalUrl,
            'title': title,
            'processedByModel': false,
            'processedContent': '$lead$content',
            'evidenceId': evidenceId,
          },
        );
      });

  void _countSearch() {
    if (_maxSearches case final limit? when _searches >= limit) {
      _budgetReached = true;
      throw const _WebUnavailable('webLookupBudgetReached');
    }
    _searches++;
  }

  void _countPageRead() {
    if (_maxPagesRead case final limit? when _pagesRead >= limit) {
      _budgetReached = true;
      throw const _WebUnavailable('webLookupBudgetReached');
    }
    _pagesRead++;
  }

  Future<ToolResult> _asTool(
    String name,
    Future<ToolResult> Function() execute,
  ) async {
    try {
      return await execute();
    } on TimeoutException {
      _budgetReached = true;
      return ToolResult(
        toolName: name,
        status: ToolExecutionStatus.failure,
        errorMessage:
            name == 'web_search' ? 'search_timeout' : 'download_timeout',
      );
    } on _WebUnavailable catch (error) {
      return ToolResult(
        toolName: name,
        status: ToolExecutionStatus.failure,
        errorMessage: error.code,
      );
    }
  }

  Future<void> _requireAutoRun(
    ToolDefinition definition,
    _RequestWindow window,
  ) async {
    window.requireRemaining();
    final access = await _policy.resolveToolAccess(definition);
    window.requireRemaining();
    if (access.executionDecision != ToolPolicyDecision.autoRun) {
      throw const _WebUnavailable('toolNotAllowed');
    }
  }

  void _checkAttempt() {
    if (_timeLimit case final limit? when _elapsed.elapsed >= limit) {
      throw TimeoutException('Recommendation web request timed out');
    }
    if (_shouldContinue?.call() == false) {
      throw const _WebUnavailable('attemptEnded');
    }
  }

  void _checkResult(ToolResult result) {
    if (result.status == ToolExecutionStatus.success) return;
    final code = result.errorMessage;
    if (code == 'search_timeout' || code == 'download_timeout') {
      throw TimeoutException('Recommendation web request timed out');
    }
    throw const _WebUnavailable('requestFailed');
  }

  Future<T> _run<T>(
    String code,
    Future<T> Function(_RequestWindow) operation,
  ) async {
    final total = _timeLimit;
    final remainingTotal = total == null ? null : total - _elapsed.elapsed;
    final limit = remainingTotal != null && remainingTotal < _requestTimeout
        ? remainingTotal
        : _requestTimeout;
    final window = _RequestWindow(limit, _shouldContinue);
    try {
      final remaining = window.requireRemaining();
      return await operation(window).timeout(remaining);
    } on TimeoutException {
      _budgetReached = true;
      throw TimeoutException('Recommendation web request timed out');
    } on _WebUnavailable {
      rethrow;
    } catch (_) {
      // Tool and settings errors can contain request data or credentials.
      throw _WebUnavailable(code);
    } finally {
      window.close();
    }
  }
}

class _RecommendationSearchHandler extends WebSearchToolHandler {
  _RecommendationSearchHandler({
    required super.webSearcher,
    required void Function(ToolResult) admit,
  }) : _admit = admit;

  final void Function(ToolResult) _admit;

  @override
  Future<ToolResult> execute(ToolExecutionContext context) async {
    final result = await super.execute(context);
    // Admit only hits in the final result that the planner can read.
    _admit(result);
    return result;
  }
}

// Expiry is checked again on dispatch because a timed-out Future can finish
// loading settings or permissions after the caller has advanced.
class _RequestWindow {
  _RequestWindow(this._limit, this._shouldContinue);

  final Duration _limit;
  final bool Function()? _shouldContinue;
  final _clock = Stopwatch()..start();
  final _ended = Completer<void>();

  Future<void> get abortTrigger => _ended.future;

  Duration requireRemaining() {
    final remaining = _limit - _clock.elapsed;
    if (_ended.isCompleted || remaining <= Duration.zero) {
      throw TimeoutException('Recommendation web request timed out');
    }
    if (_shouldContinue?.call() == false) {
      throw const _WebUnavailable('attemptEnded');
    }
    return remaining;
  }

  void close() => _ended.complete();
}

String? _text(Object? value) =>
    value is String && value.trim().isNotEmpty ? value.trim() : null;

String _excerpt(String value, int runes) =>
    String.fromCharCodes(value.runes.take(runes));

Uri? _publicUrl(Object? value) {
  final text = _text(value);
  final uri = text == null ? null : Uri.tryParse(text)?.removeFragment();
  return uri != null && isPublicImageUrl(uri.toString()) ? uri : null;
}

class _WebUnavailable implements Exception {
  const _WebUnavailable(this.code);

  final String code;

  @override
  String toString() => 'Recommendation web request unavailable ($code)';
}

// A search request carries the configured provider's credential.
class _SearchTransport extends http.BaseClient {
  _SearchTransport(this._inner, this._window, this._onStart);

  final http.Client _inner;
  final _RequestWindow _window;
  final void Function() _onStart;
  _WebUnavailable? admissionFailure;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    _window.requireRemaining();
    request.followRedirects = false;
    try {
      _onStart();
    } on _WebUnavailable catch (error) {
      admissionFailure = error;
      rethrow;
    }
    return _inner.send(request);
  }
}

// The existing page reader bounds redirect hops. Inspect every individual
// target before it leaves this wrapper, including redirects on native hosts.
class _PageTransport extends http.BaseClient {
  _PageTransport(
    this._inner, {
    required this.window,
    required this.authorize,
    required this.onStart,
  });

  final http.Client _inner;
  final _RequestWindow window;
  final Future<void> Function() authorize;
  final void Function() onStart;
  var _started = false;
  _WebUnavailable? admissionFailure;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final url = _publicUrl(request.url.toString());
    if (request.method != 'GET' || url == null) {
      throw const _WebUnavailable('unsafePageTarget');
    }
    try {
      await authorize();
      window.requireRemaining();
      if (!_started) {
        onStart();
        _started = true;
      }
    } on _WebUnavailable catch (error) {
      admissionFailure = error;
      rethrow;
    }
    window.requireRemaining();
    return _inner.send(
      http.AbortableRequest('GET', url, abortTrigger: window.abortTrigger)
        ..followRedirects = false,
    );
  }
}
