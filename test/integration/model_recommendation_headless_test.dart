import 'dart:async';
import 'dart:convert';

import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/llm_model_discovery_service.dart';
import 'package:ai_chat/services/model_recommendation_runner.dart';
import 'package:ai_chat/services/model_recommendation_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _provider = LlmProviderConfig(
  id: 'example',
  name: 'Example models',
  baseUrl: 'https://models.example.org/v1/chat/completions',
  apiKey: 'catalog-only-key',
  apiStyle: ApiStyle.chatCompletions,
  models: [LlmProviderModel(id: 'existing-model', name: 'My alias')],
  sideModelId: 'existing-model',
);

http.Response _catalogResponse() => http.Response(
      jsonEncode({
        'data': [
          {
            'id': 'vision-model',
            'input_modalities': ['text', 'image'],
            'output_modalities': ['text'],
          },
          for (var index = 1; index < 90; index++) {'id': 'other-model-$index'},
        ],
      }),
      200,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('headless catalog, native recommendation, web evidence and draft',
      () async {
    SharedPreferences.setMockInitialValues({});
    final repository = AppSettingsRepository(
        await SharedPreferences.getInstance(),
        localDefaultsLoader: () async => null);
    await repository.saveProvider(_provider);
    await repository.saveAdditionalConfigValue(
        key: 'web_search.tavily_api_key', value: 'search-only-key');
    final requests = <String>[];
    final client = _AttemptClient((request) async {
      requests.add('${request.method} ${request.url.host}');
      switch (request.url.host) {
        case 'models.example.org':
          expect(request.url.path, '/v1/models');
          expect(request.headers['Authorization'], 'Bearer catalog-only-key');
          return _catalogResponse();
        case 'api.tavily.com':
          final payload = jsonDecode(request.body) as Map;
          expect(payload['query'], 'vision-model official image input');
          return http.Response(
            jsonEncode({
              'results': [
                {
                  'title': 'Vision model limits',
                  'url': 'https://docs.example.org/vision',
                  'content': 'Vision model details',
                },
                {
                  'title': 'Vision model compatibility',
                  'url': 'https://docs.example.org/compatibility',
                  'content': 'Vision model compatibility',
                },
              ],
            }),
            200,
          );
        case 'docs.example.org':
          return http.Response(
            request.url.path == '/vision'
                ? '<html><title>Vision model</title><main><p>Vision model accepts pictures as input and returns text.</p></main></html>'
                : '<html><title>Compatibility</title><main><p>This endpoint only accepts text input for the vision model.</p></main></html>',
            200,
            headers: {'content-type': 'text/html; charset=utf-8'},
          );
        case 'analyst.example.org':
          expect(request.url.path, '/v1/chat/completions');
          final payload = jsonDecode(request.body) as Map;
          expect(payload['model'], 'test-analyst');
          expect(request.body, isNot(contains('catalog-only-key')));
          expect(request.body, isNot(contains('search-only-key')));
          final tools = payload['tools'] as List;
          final function = (tools.single as Map)['function'] as Map;
          final name = function['name'] as String;
          expect(request.body, contains('other-model-89'));
          if (name == 'submit_model_search_queries') {
            return _toolStream(name, {
              'queries': ['vision-model official image input'],
            });
          }
          expect(name, 'submit_model_recommendation');
          expect(request.body, contains('Vision model accepts pictures'));
          return _toolStream(name, {
            'recommendations': [
              {
                'modelId': 'vision-model',
                'role': 'primary',
                'reason': 'Supports picture input for review.',
                'evidenceIds': ['web-1'],
              },
            ],
            'observations': [
              {
                'modelId': 'vision-model',
                'field': 'inputModalities.image',
                'value': true,
                'evidenceId': 'web-1',
              },
              {
                'modelId': 'vision-model',
                'field': 'inputModalities.image',
                'value': false,
                'evidenceId': 'web-2',
              },
            ],
          });
        default:
          fail('Unexpected request in headless workflow');
      }
    });

    final result = await runModelRecommendation(
      repository: repository,
      provider: _provider,
      analyst: const LLMConfig(
        apiKey: 'analyst-only-key',
        apiUrl: 'https://analyst.example.org/v1/chat/completions',
        apiStyle: ApiStyle.chatCompletions,
        model: 'test-analyst',
      ),
      purpose: 'Pick a chat model to review screenshots.',
      budget: ModelRecommendationBudget(
        timeLimit: const Duration(seconds: 5),
        requestTimeout: const Duration(seconds: 1),
        maxCatalogPages: 2,
        maxSearches: 1,
        maxPagesRead: 2,
        maxRecommendations: 3,
      ),
      allowWebResearch: true,
      createClient: () => client,
    );
    expect(requests, [
      'GET models.example.org',
      'POST analyst.example.org',
      'POST api.tavily.com',
      'GET docs.example.org',
      'GET docs.example.org',
      'POST analyst.example.org',
    ]);
    expect(client.closed, isTrue);
    expect(result.report.status, ModelRecommendationStatus.complete);
    expect(result.report.catalog.models, hasLength(90));
    final report = result.report.toJson();
    final observations = (report['observations'] as List).cast<Map>();
    expect(observations.map((item) => item['source']),
        ['modelInterpretation', 'modelInterpretation']);
    expect(
        observations.map((item) => item['conflictingSources']), [true, true]);
    expect(observations.last['conflictsWithCatalog'], isTrue);
    final vision = (report['models'] as List).first as Map;
    expect(vision['features']['inputModalities'], contains('image'));
    expect((report['recommendations'] as List).single['verificationRequired'],
        isTrue);
    expect(jsonEncode(report), isNot(contains('only-key')));
    expect(jsonEncode(report), isNot(contains('accepts pictures')));

    final saved = (await repository.getProviders()).single;
    expect(saved.models.map((model) => model.id), ['existing-model']);
    final edited = result.draft.merge(
      current: saved,
      catalogRevision: result.report.catalogRevision,
      selectedModelIds: ['vision-model'],
    );
    expect(edited.models.map((model) => model.id),
        ['existing-model', 'vision-model']);
    expect(edited.models.first.name, 'My alias');
    expect(edited.models.last.supportsImageGeneration, isFalse);
    await repository.saveProvider(edited);
    expect(
        (await repository.getProviders()).single.sideModelId, 'existing-model');
    expect((await repository.getSelectionState()).selectedModelId,
        'existing-model');
  });

  test(
      'the research deadline preserves the catalog and rejects invalid evidence',
      () async {
    final web = _StalledRead();
    final report = await ModelRecommendationService(
      discovery: LlmModelDiscoveryService(
        httpClient: MockClient((_) async => _catalogResponse()),
      ),
      planner: _UnsafeDraft(),
      web: web,
    ).run(
      provider: _provider,
      purpose: 'Find a model capable of viewing a picture.',
      budget: ModelRecommendationBudget(
        timeLimit: const Duration(seconds: 2),
        requestTimeout: const Duration(milliseconds: 50),
        maxCatalogPages: 1,
        maxSearches: 1,
        maxPagesRead: 1,
        maxRecommendations: 3,
      ),
    );
    expect(web.searches, 1);
    expect(web.reads, 1);
    expect(report.status, ModelRecommendationStatus.budgetReached);
    expect(report.catalog.models, hasLength(90));
    final json = report.toJson();
    expect(json['evidence'], isEmpty);
    expect(json['observations'], isEmpty);
    expect((json['recommendations'] as List).single['modelId'], 'vision-model');
    web.latePage.complete((
      url: Uri.parse('https://docs.example.org/late'),
      title: 'Late document',
      content: 'Late evidence',
    ));
    expect(report.toJson()['evidence'], isEmpty);
  });
}

http.Response _toolStream(String name, Map<String, Object?> arguments) {
  const id = 'chatcmpl-headless';
  final chunk = jsonEncode({
    'id': id,
    'object': 'chat.completion.chunk',
    'created': 1,
    'model': 'test-analyst',
    'choices': [
      {
        'index': 0,
        'delta': {
          'role': 'assistant',
          'tool_calls': [
            {
              'index': 0,
              'id': 'call-result',
              'type': 'function',
              'function': {'name': name, 'arguments': jsonEncode(arguments)},
            },
          ],
        },
        'finish_reason': 'tool_calls',
      },
    ],
  });
  return http.Response(
    'data: $chunk\n\ndata: [DONE]\n\n',
    200,
    headers: {'content-type': 'text/event-stream'},
  );
}

class _AttemptClient extends MockClient {
  _AttemptClient(super.fn);

  bool closed = false;

  @override
  void close() {
    closed = true;
    super.close();
  }
}

class _StalledRead implements ModelRecommendationWeb {
  final latePage = Completer<({Uri url, String title, String content})?>();
  int searches = 0;
  int reads = 0;

  @override
  Future<List<Uri>> search(String query, {Duration? timeLimit}) async {
    searches++;
    return [Uri.parse('https://docs.example.org/late')];
  }

  @override
  Future<({Uri url, String title, String content})?> read(Uri url,
      {Duration? timeLimit}) {
    reads++;
    return latePage.future;
  }
}

class _UnsafeDraft implements ModelRecommendationPlanner {
  @override
  Future<List<String>> planSearch({
    required List<Map<String, Object?>> catalog,
    required String purpose,
    required int maxQueries,
  }) async =>
      ['vision model endpoints', 'extra query'];

  @override
  Future<Map<String, Object?>> recommend({
    required List<Map<String, Object?>> catalog,
    required String purpose,
    required List<Map<String, Object?>> evidence,
    required int maxRecommendations,
  }) async =>
      {
        'recommendations': [
          {
            'modelId': 'fabricated-model',
            'role': 'primary',
            'reason': 'Invented model',
            'evidenceIds': [],
          },
          {
            'modelId': 'other-model-1',
            'role': 'side',
            'reason': 'Fabricated research',
            'evidenceIds': ['unread-page'],
          },
          {
            'modelId': 'vision-model',
            'role': 'primary',
            'reason': 'The catalog declares image input',
            'evidenceIds': [],
          },
        ],
        'observations': [
          {
            'modelId': 'vision-model',
            'field': 'image.generation',
            'value': true,
            'evidenceId': 'unread-page',
          },
        ],
      };
}
