import 'dart:async';

import 'package:http/http.dart' as http;

import '../models/tool/tool_definition.dart';
import '../models/tool/tool_policy.dart';
import '../models/tool/tool_result.dart';
import '../repositories/app_settings_repository.dart';
import '../tools/handlers/fetch_webpage_tool_handler.dart';
import '../tools/handlers/web_search_tool_handler.dart';
import 'default_tool_adapters.dart';
import 'model_recommendation_service.dart';
import 'tool_policy_service.dart';
import 'tool_result_context_projector.dart';
import 'web_search_images.dart';

/// Read-only search and page tools scoped to one recommendation attempt.
class ModelRecommendationWebTools implements ModelRecommendationWeb {
  ModelRecommendationWebTools({
    required AppSettingsRepository repository,
    required http.Client client,
    required Duration requestTimeout,
    bool Function()? shouldContinue,
  })  : _repository = repository,
        _client = client,
        _requestTimeout = requestTimeout,
        _shouldContinue = shouldContinue,
        _policy = ToolPolicyService(repository: repository) {
    if (requestTimeout <= Duration.zero) {
      throw ArgumentError.value(requestTimeout, 'requestTimeout');
    }
  }

  final AppSettingsRepository _repository;
  final http.Client _client;
  final Duration _requestTimeout;
  final bool Function()? _shouldContinue;
  final ToolPolicyService _policy;
  final _candidates = <Uri>{};

  @override
  Future<List<Uri>> search(String query, {Duration? timeLimit}) =>
      _run('searchFailed', timeLimit, (window) async {
        final config = await _repository.getAdditionalConfig();
        window.requireRemaining();
        final provider = _text(config['web_search.provider']) ?? 'tavily';
        final apiKey = _text(config['web_search.tavily_api_key']);
        if (provider != 'tavily' || apiKey == null) {
          throw const _WebUnavailable('searchNotConfigured');
        }

        Future<ToolResult> lookup({
          required String query,
          int? maxResults,
          bool includeImages = false,
        }) =>
            buildTavilyWebSearcher(
              client: _SearchTransport(_client, window),
              searchTimeout: window.requireRemaining(),
            )(
              query: query,
              apiKey: apiKey,
              baseUrl: _text(config['web_search.tavily_base_url']),
              maxResults: maxResults,
            );

        final definition = WebSearchToolHandler(webSearcher: lookup).definition;
        await _requireAutoRun(definition, window);
        final result = await lookup(query: query);
        window.requireRemaining();
        _checkResult(result);
        final raw = result.data['results'];
        if (raw is! List) return const [];
        final urls = <Uri>{
          for (final row in raw.whereType<Map>())
            if (_publicUrl(row['url']) case final url?) url,
        };
        _candidates.addAll(urls);
        return List.unmodifiable(urls);
      });

  @override
  Future<({Uri url, String title, String content})?> read(
    Uri url, {
    Duration? timeLimit,
  }) =>
      _run('readFailed', timeLimit, (window) async {
        final candidate = _publicUrl(url.toString());
        if (candidate == null || !_candidates.contains(candidate)) {
          throw const _WebUnavailable('notSearchCandidate');
        }
        late final ToolDefinition definition;
        final fetch = buildDefaultWebpageFetcher(
          client: _PageTransport(
            _client,
            window: window,
            authorize: () => _requireAutoRun(definition, window),
          ),
          downloadTimeout: window.requireRemaining(),
        );
        definition = FetchWebpageToolHandler(webpageFetcher: fetch).definition;
        // Direct reads request a readable excerpt and make no model call.
        final result =
            await fetch(groupId: 0, url: candidate.toString(), prompt: '');
        window.requireRemaining();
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
    Duration? timeLimit,
    Future<T> Function(_RequestWindow) operation,
  ) async {
    final limit = timeLimit != null && timeLimit < _requestTimeout
        ? timeLimit
        : _requestTimeout;
    final window = _RequestWindow(limit, _shouldContinue);
    try {
      final remaining = window.requireRemaining();
      return await operation(window).timeout(remaining);
    } on TimeoutException {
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
  _SearchTransport(this._inner, this._window);

  final http.Client _inner;
  final _RequestWindow _window;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    _window.requireRemaining();
    request.followRedirects = false;
    return _inner.send(request);
  }
}

// The existing page reader bounds redirect hops. Inspect every individual
// target before it leaves this wrapper, including redirects on native hosts.
class _PageTransport extends http.BaseClient {
  _PageTransport(this._inner, {required this.window, required this.authorize});

  final http.Client _inner;
  final _RequestWindow window;
  final Future<void> Function() authorize;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final url = _publicUrl(request.url.toString());
    if (request.method != 'GET' || url == null) {
      throw const _WebUnavailable('unsafePageTarget');
    }
    await authorize();
    window.requireRemaining();
    return _inner.send(
      http.AbortableRequest('GET', url, abortTrigger: window.abortTrigger)
        ..followRedirects = false,
    );
  }
}
