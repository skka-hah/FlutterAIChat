import 'dart:async';
import 'dart:convert';

import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/model_recommendation_web.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const searchEndpoint = 'https://search.example.com/search';
  const source = 'https://docs.example.com/models';
  const canonicalSource = 'https://docs.example.com/catalog/models';
  const timeout = Duration(seconds: 2);
  const shortTimeLimit = Duration(milliseconds: 100);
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
    final client = _RecordingClient((request) {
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

    await expectLater(
      tools.read(Uri.parse(source)),
      throwsException,
    );
    final candidates = await tools.search('official model capabilities');
    expect(candidates, [Uri.parse(source)]);
    final evidence = await tools.read(candidates.single);
    expect(evidence?.url, Uri.parse(canonicalSource));
    expect(evidence?.title, 'Model catalog');
    expect(evidence?.content, contains('text and image inputs'));
    expect(client.requests.map((request) => request.followRedirects),
        everyElement(isFalse));
    expect(client.requests, hasLength(3));
    expect(client.closed, isFalse);
  });

  test('refreshes read-only tool policy before each operation', () async {
    final client =
        _RecordingClient((request) => _searchResults(request, [source]));
    final tools = ModelRecommendationWebTools(
      repository: repository,
      client: client,
      requestTimeout: timeout,
    );

    await repository.addBlockedToolName('web_search');
    await expectLater(tools.search('public models'), throwsException);
    expect(client.requests, isEmpty);

    await repository.removeBlockedToolName('web_search');
    final url = (await tools.search('public models')).single;
    await repository.addBlockedToolName('fetch_webpage');
    await expectLater(tools.read(url), throwsException);
    expect(client.requests.map((request) => request.method), ['POST']);
  });

  test('does not follow a page redirect to a non-public target', () async {
    final client = _RecordingClient((request) {
      if (request.method == 'POST') return _searchResults(request, [source]);
      return _response(request, 302, location: 'https://127.0.0.1/private');
    });
    final tools = ModelRecommendationWebTools(
      repository: repository,
      client: client,
      requestTimeout: timeout,
    );
    final url = (await tools.search('public models')).single;
    await expectLater(tools.read(url), throwsException);
    expect(client.requests.map((request) => request.url.toString()),
        [searchEndpoint, source]);
  });

  test('excludes upstream failure details from exceptions', () async {
    final client = _RecordingClient(
      (request) => _response(request, 401, body: 'upstream-secret'),
    );
    final tools = ModelRecommendationWebTools(
      repository: repository,
      client: client,
      requestTimeout: timeout,
    );
    await expectLater(
      tools.search('public models'),
      throwsA(predicate<Object>((error) {
        final message = error.toString();
        return error is Exception &&
            message.contains('requestFailed') &&
            !message.contains('upstream-secret') &&
            !message.contains('search-secret');
      })),
    );
  });

  test('losing attempt ownership stops further requests', () async {
    var active = true;
    final client = _RecordingClient(
      (request) => _searchResults(request, [source]),
    );
    final tools = ModelRecommendationWebTools(
      repository: repository,
      client: client,
      requestTimeout: timeout,
      shouldContinue: () => active,
    );
    final url = (await tools.search('public models')).single;
    active = false;
    await expectLater(tools.read(url), throwsException);
    await expectLater(tools.search('another query'), throwsException);
    expect(client.requests, hasLength(1));
  });

  test('expired search cannot send after delayed settings become available',
      () async {
    final delayed = _DelayedSettingsRepository(preferences);
    final held = Completer<Map<String, dynamic>>();
    delayed.additionalConfig = held.future;
    final client =
        _RecordingClient((request) => _searchResults(request, [source]));
    final tools = ModelRecommendationWebTools(
      repository: delayed,
      client: client,
      requestTimeout: timeout,
    );

    await expectLater(
      tools.search('expired query', timeLimit: shortTimeLimit),
      throwsA(isA<TimeoutException>()),
    );
    expect(delayed.configRequests, 1);
    held.complete(await repository.getAdditionalConfig());
    await Future<void>.delayed(Duration.zero);
    expect(client.requests, isEmpty);

    expect(await tools.search('fresh query'), [Uri.parse(source)]);
    expect(client.requests, hasLength(1));
  });

  test('expired read cannot send after delayed policy allows it', () async {
    final delayed = _DelayedSettingsRepository(preferences);
    final client = _RecordingClient((request) {
      if (request.method == 'POST') return _searchResults(request, [source]);
      return _response(request, 200,
          body: '<p>Public model documentation.</p>');
    });
    final tools = ModelRecommendationWebTools(
      repository: delayed,
      client: client,
      requestTimeout: timeout,
    );
    final url = (await tools.search('public models')).single;
    final held = Completer<Set<String>>();
    delayed.blockedTools = held.future;

    await expectLater(
      tools.read(url, timeLimit: shortTimeLimit),
      throwsA(isA<TimeoutException>()),
    );
    expect(delayed.blockedToolRequests, 1);
    held.complete({});
    await Future<void>.delayed(Duration.zero);
    expect(client.requests.map((request) => request.method), ['POST']);

    expect((await tools.read(url))?.content, contains('Public model'));
    expect(client.requests.map((request) => request.method), ['POST', 'GET']);
  });

  test('page deadline signals abort without closing injected transport',
      () async {
    Future<void>? abort;
    final client = _RecordingClient((request) {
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
    final url = (await tools.search('public models')).single;
    await expectLater(tools.read(url), throwsA(isA<TimeoutException>()));
    await abort!.timeout(timeout);
    expect(client.closed, isFalse);
  });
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

class _RecordingClient extends http.BaseClient {
  _RecordingClient(this._respond);

  final http.StreamedResponse Function(http.BaseRequest request) _respond;
  final requests = <http.BaseRequest>[];
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request);
    return _respond(request);
  }

  @override
  void close() => closed = true;
}
