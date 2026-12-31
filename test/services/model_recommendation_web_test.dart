@Tags(['unit'])
library;

import 'dart:async';
import 'dart:convert';

import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/model_recommendation_web.dart';
import 'package:ai_chat/services/tool_result_context_projector.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/core/tool_runtime_registry.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../testing/testing.dart';

void main() {
  const searchEndpoint = 'https://search.example.com/search';
  const source = 'https://docs.example.com/models';
  const canonicalSource = 'https://docs.example.com/catalog/models';
  const timeout = Duration(seconds: 2);
  const shortTimeout = Duration(milliseconds: 100);
  late SharedPreferences preferences;
  late AppSettingsRepository repository;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    preferences = await SharedPreferences.getInstance();
    repository = AppSettingsRepository(
      preferences,
      localDefaultsLoader: () async => null,
    );
    await repository.saveAdditionalConfigValue(
      key: 'web_search.tavily_api_key',
      value: 'search-secret',
    );
    await repository.saveAdditionalConfigValue(
      key: 'web_search.tavily_base_url',
      value: searchEndpoint,
    );
  });

  test('reuses configured search, then reads only admitted evidence', () async {
    final client = FakeHttpClient(streamedHandler: (request) async {
      if (request.method == 'POST') {
        expect(request.url.toString(), searchEndpoint);
        final body = jsonDecode((request as http.Request).body) as Map;
        expect(body['query'], 'official model capabilities');
        expect(body['api_key'], 'search-secret');
        expect(body['include_images'], isNull);
        return _searchResults(request, [
          '$source#features',
          source,
          'https://127.0.0.1/models',
          'https://[::1]/models',
          'https://host.local/models',
          'https://user:password@docs.example.com/models',
          '$source?access_token=do-not-read',
          'http://docs.example.com/insecure',
        ]);
      }
      expect(request.headers['Authorization'], isNull);
      expect(request, isA<http.AbortableRequest>());
      if (request.url.toString() == source) {
        return _response(request, 302, location: '/catalog/models');
      }
      expect(request.url.toString(), canonicalSource);
      return _response(
        request,
        200,
        body: '<html><head><title>Model catalog</title></head><body><main>'
            '<p>This model supports text and image inputs.</p>'
            '</main></body></html>',
      );
    });
    final tools = ModelRecommendationWebTools(
      repository: repository,
      client: client,
      requestTimeout: timeout,
    );

    final registry = ToolRuntimeRegistry(handlers: tools.handlers);
    expect((await _read(registry, source)).status, ToolExecutionStatus.failure);
    final search = await _search(registry, 'official model capabilities');
    expect(_urls(search), [source]);
    final page = await _read(registry, source);
    expect(page.data['finalUrl'], canonicalSource);
    expect(page.data['title'], 'Model catalog');
    expect(page.data['processedContent'], contains('text and image inputs'));
    expect(client.recordedRequests.map((request) => request.followRedirects),
        everyElement(isFalse));
    expect(client.recordedRequests, hasLength(3));
    expect(client.isClosed, isFalse);
  });

  test('refreshes read-only tool policy before each operation', () async {
    final client = FakeHttpClient(
      streamedHandler: (request) async => _searchResults(request, [source]),
    );
    final tools = ModelRecommendationWebTools(
      repository: repository,
      client: client,
      requestTimeout: timeout,
    );
    final registry = ToolRuntimeRegistry(handlers: tools.handlers);

    await repository.addBlockedToolName('web_search');
    expect((await _search(registry, 'public models')).errorMessage,
        'toolNotAllowed');
    expect(client.recordedRequests, isEmpty);

    await repository.removeBlockedToolName('web_search');
    final url = _urls(await _search(registry, 'public models')).single;
    await repository.addBlockedToolName('fetch_webpage');
    expect((await _read(registry, url)).errorMessage, 'toolNotAllowed');
    expect(client.recordedRequests.map((request) => request.method), ['POST']);
  });

  test('does not follow a page redirect to a non-public target', () async {
    final client = FakeHttpClient(streamedHandler: (request) async {
      if (request.method == 'POST') return _searchResults(request, [source]);
      return _response(request, 302, location: 'https://127.0.0.1/private');
    });
    final tools = ModelRecommendationWebTools(
      repository: repository,
      client: client,
      requestTimeout: timeout,
    );
    final registry = ToolRuntimeRegistry(handlers: tools.handlers);
    final url = _urls(await _search(registry, 'public models')).single;
    expect((await _read(registry, url)).status, ToolExecutionStatus.failure);
    expect(client.recordedRequests.map((request) => request.url.toString()),
        [searchEndpoint, source]);
  });

  test('excludes upstream failure details from tool results', () async {
    final client = FakeHttpClient(
      streamedHandler: (request) async =>
          _response(request, 401, body: 'upstream-secret'),
    );
    final tools = ModelRecommendationWebTools(
      repository: repository,
      client: client,
      requestTimeout: timeout,
    );
    final registry = ToolRuntimeRegistry(handlers: tools.handlers);
    final result = await _search(registry, 'public models');
    expect(result.status, ToolExecutionStatus.failure);
    expect(result.errorMessage, 'requestFailed');
    final payload = jsonEncode(result.toJson());
    expect(payload, isNot(contains('upstream-secret')));
    expect(payload, isNot(contains('search-secret')));
  });

  test('losing attempt ownership stops further requests', () async {
    var active = true;
    final client = FakeHttpClient(
      streamedHandler: (request) async => _searchResults(request, [source]),
    );
    final tools = ModelRecommendationWebTools(
      repository: repository,
      client: client,
      requestTimeout: timeout,
      shouldContinue: () => active,
    );
    final registry = ToolRuntimeRegistry(handlers: tools.handlers);
    final url = _urls(await _search(registry, 'public models')).single;
    active = false;
    expect((await _read(registry, url)).errorMessage, 'attemptEnded');
    expect((await _search(registry, 'another query')).errorMessage,
        'attemptEnded');
    expect(client.recordedRequests, hasLength(1));
  });

  test('registered tools enforce actual budgets and replay issued evidence',
      () async {
    final client = FakeHttpClient(streamedHandler: (request) async {
      if (request.method == 'POST') return _searchResults(request, [source]);
      return _response(
        request,
        200,
        body: '<html><head><title>Evidence title</title></head><body>'
            '<main><p>Direct page evidence.</p></main></body></html>',
      );
    });
    final tools = ModelRecommendationWebTools(
      repository: repository,
      client: client,
      requestTimeout: timeout,
      maxSearches: 1,
      maxPagesRead: 1,
    );
    final registry = ToolRuntimeRegistry(handlers: tools.handlers);
    expect(registry.getAllDefinitions().map((item) => item.name),
        ['web_search', 'fetch_webpage']);

    final searchResult = await _execute(registry, 'web_search', {
      'queries': ['first source', 'second source'],
    });
    expect(searchResult.status, ToolExecutionStatus.success);
    expect(searchResult.data['results'], hasLength(1));
    expect(tools.searches, 1);
    expect(tools.pagesRead, 0);
    expect(tools.budgetReached, isTrue);
    expect(tools.evidenceById, isEmpty);

    final guessed = await _execute(registry, 'fetch_webpage', {
      'url': 'https://docs.example.com/guessed',
    });
    expect(guessed.status, ToolExecutionStatus.failure);
    expect(tools.pagesRead, 0);

    final pageResult = await _execute(registry, 'fetch_webpage', {
      'url': source,
      'prompt': 'Find capability details',
    });
    final evidenceId = pageResult.data['evidenceId'];
    expect(evidenceId, 'web-1');
    final evidence = tools.evidenceById[evidenceId]!;
    expect(evidence['url'], source);
    expect(evidence['title'], 'Evidence title');
    expect(evidence['content'], contains('Direct page evidence.'));
    expect(DateTime.parse(evidence['checkedAt']! as String).isUtc, isTrue);
    final replay =
        const ToolResultContextProjector().projectToContextText(pageResult);
    expect(replay, contains('Evidence ID: web-1'));
    expect(replay, contains(evidence['content']));
    expect(tools.pagesRead, 1);

    final skipped = await _execute(registry, 'fetch_webpage', {'url': source});
    expect(skipped.status, ToolExecutionStatus.failure);
    expect(skipped.errorMessage, 'webLookupBudgetReached');
    expect(tools.evidenceById, hasLength(1));
    expect(client.recordedRequests.map((request) => request.method),
        ['POST', 'GET']);
  });

  test('expired search cannot send after delayed settings become available',
      () async {
    final delayed = _DelayedSettingsRepository(preferences);
    final held = Completer<Map<String, dynamic>>();
    delayed.additionalConfig = held.future;
    final client = FakeHttpClient(
      streamedHandler: (request) async => _searchResults(request, [source]),
    );
    final tools = ModelRecommendationWebTools(
      repository: delayed,
      client: client,
      requestTimeout: shortTimeout,
    );
    final registry = ToolRuntimeRegistry(handlers: tools.handlers);

    final result = await _search(registry, 'expired query');
    expect(result.errorMessage, 'search_timeout');
    expect(delayed.configRequests, 1);
    held.complete(await repository.getAdditionalConfig());
    await Future<void>.delayed(Duration.zero);
    expect(client.recordedRequests, isEmpty);

    expect(_urls(await _search(registry, 'fresh query')), [source]);
    expect(client.recordedRequests, hasLength(1));
  });

  test('expired read cannot send after delayed policy allows it', () async {
    final delayed = _DelayedSettingsRepository(preferences);
    final client = FakeHttpClient(streamedHandler: (request) async {
      if (request.method == 'POST') return _searchResults(request, [source]);
      return _response(request, 200,
          body: '<p>Public model documentation.</p>');
    });
    final tools = ModelRecommendationWebTools(
      repository: delayed,
      client: client,
      requestTimeout: shortTimeout,
    );
    final registry = ToolRuntimeRegistry(handlers: tools.handlers);
    final url = _urls(await _search(registry, 'public models')).single;
    final held = Completer<Set<String>>();
    delayed.blockedTools = held.future;

    final result = await _read(registry, url);
    expect(result.errorMessage, 'download_timeout');
    expect(delayed.blockedToolRequests, 1);
    held.complete({});
    await Future<void>.delayed(Duration.zero);
    expect(client.recordedRequests.map((request) => request.method), ['POST']);

    expect((await _read(registry, url)).data['processedContent'],
        contains('Public model'));
    expect(client.recordedRequests.map((request) => request.method),
        ['POST', 'GET']);
  });

  test('page deadline signals abort without closing injected transport',
      () async {
    Future<void>? abort;
    final client = FakeHttpClient(streamedHandler: (request) async {
      if (request.method == 'POST') return _searchResults(request, [source]);
      abort = (request as http.AbortableRequest).abortTrigger;
      final bytes = StreamController<List<int>>();
      unawaited(abort!.then((_) {
        if (!bytes.isClosed) unawaited(bytes.close());
      }));
      return http.StreamedResponse(bytes.stream, 200, request: request);
    });
    final tools = ModelRecommendationWebTools(
      repository: repository,
      client: client,
      requestTimeout: const Duration(milliseconds: 150),
    );
    final registry = ToolRuntimeRegistry(handlers: tools.handlers);
    final url = _urls(await _search(registry, 'public models')).single;
    expect((await _read(registry, url)).errorMessage, 'download_timeout');
    await abort!.timeout(timeout);
    expect(client.isClosed, isFalse);
  });

  test('supports non-Tavily search providers such as Exa', () async {
    await repository.saveAdditionalConfigValues({
      'web_search.provider': 'exa',
      'web_search.tavily_api_key': null,
      'web_search.tavily_base_url': null,
      'web_search.exa_api_key': 'exa-secret',
    });
    final client = FakeHttpClient(streamedHandler: (request) async {
      expect(request.url.toString(), 'https://api.exa.ai/search');
      expect(request.headers['x-api-key'], 'exa-secret');
      return _response(
        request,
        200,
        body: jsonEncode({
          'results': [
            {
              'url': source,
              'title': 'Model Specs',
              'highlights': ['Supports vision and tool calls.'],
            },
          ],
        }),
      );
    });
    final tools = ModelRecommendationWebTools(
      repository: repository,
      client: client,
      requestTimeout: timeout,
    );
    final registry = ToolRuntimeRegistry(handlers: tools.handlers);
    final search = await _search(registry, 'model specs');
    expect(search.status, ToolExecutionStatus.success);
    expect(search.data['provider'], 'exa');
    expect(_urls(search), [source]);
  });
}

Future<ToolResult> _search(ToolRuntimeRegistry registry, String query) =>
    _execute(registry, 'web_search', {'query': query});

Future<ToolResult> _read(ToolRuntimeRegistry registry, String url) =>
    _execute(registry, 'fetch_webpage', {'url': url});

Iterable<String> _urls(ToolResult result) => (result.data['results'] as List)
    .map((row) => (row as Map)['url'] as String);

Future<ToolResult> _execute(
  ToolRuntimeRegistry registry,
  String name,
  Map<String, dynamic> arguments,
) async {
  final handler = registry.findHandler(name)!;
  final now = DateTime.utc(2026, 12, 29);
  final resolution = await handler.normalizeArguments(
    rawArguments: arguments,
    userMessage: 'Recommend suitable models',
    history: const [],
    now: now,
  );
  expect(resolution.isValid, isTrue);
  return handler.execute(ToolExecutionContext(
    groupId: 7,
    toolName: name,
    arguments: resolution.normalizedArguments,
    history: const [],
    now: now,
  ));
}

class _DelayedSettingsRepository extends AppSettingsRepository {
  _DelayedSettingsRepository(super.preferences)
      : super(localDefaultsLoader: () async => null);

  Future<Map<String, dynamic>>? additionalConfig;
  Future<Set<String>>? blockedTools;
  int configRequests = 0;
  int blockedToolRequests = 0;

  @override
  Future<Map<String, dynamic>> getAdditionalConfig() async {
    if (additionalConfig case final pending?) {
      configRequests++;
      return pending;
    }
    return super.getAdditionalConfig();
  }

  @override
  Future<Set<String>> getBlockedToolNames() async {
    if (blockedTools case final pending?) {
      blockedToolRequests++;
      return pending;
    }
    return super.getBlockedToolNames();
  }
}

http.StreamedResponse _searchResults(
        http.BaseRequest request, List<String> urls) =>
    _response(
      request,
      200,
      body: jsonEncode({
        'results': [
          for (final url in urls) {'url': url, 'title': 'Result'},
        ],
      }),
    );

http.StreamedResponse _response(
  http.BaseRequest request,
  int status, {
  String body = '',
  String? location,
}) =>
    http.StreamedResponse(
      Stream.value(utf8.encode(body)),
      status,
      headers: {if (location != null) 'location': location},
      request: request,
    );
