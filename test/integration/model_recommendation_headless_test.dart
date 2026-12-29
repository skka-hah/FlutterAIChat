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
import 'package:ai_chat/tools/handlers/submit_model_recommendation_tool_handler.dart';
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
const _analyst = LLMConfig(
  apiKey: 'analyst-only-key',
  apiUrl: 'https://analyst.example.org/v1/chat/completions',
  apiStyle: ApiStyle.chatCompletions,
  model: 'test-analyst',
);
const _submitTool = SubmitModelRecommendationToolHandler.toolName;
const _visionUrl = 'https://docs.example.org/vision';
const _compatibilityUrl = 'https://docs.example.org/compatibility';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppSettingsRepository repository;
  late SharedPreferences preferences;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    preferences = await SharedPreferences.getInstance();
    repository = AppSettingsRepository(
      preferences,
      localDefaultsLoader: () async => null,
    );
    await repository.saveProvider(_provider);
    await repository.saveAdditionalConfigValue(
        key: 'web_search.tavily_api_key', value: 'search-only-key');
  });

  test('real harness pairs search, page evidence and report before final text',
      () async {
    final before = _settingsSnapshot(preferences);
    final requests = <String>[];
    var round = 0;
    late String visionEvidence;
    late String compatibilityEvidence;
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
          expect(payload['api_key'], 'search-only-key');
          return _searchResponse([_visionUrl, _compatibilityUrl]);
        case 'docs.example.org':
          expect(request.headers['Authorization'], isNull);
          return request.url.path == '/vision'
              ? _html(
                  'Vision model accepts pictures as input and returns text or audio.')
              : _html(
                  'This endpoint only accepts text input for the vision model.');
        case 'analyst.example.org':
          final payload = _analystPayload(request);
          expect(request.body, contains('other-model-89'));
          final tools = _offeredTools(payload);
          switch (++round) {
            case 1:
              expect(
                  tools,
                  unorderedEquals(
                      ['web_search', 'fetch_webpage', _submitTool]));
              return _toolStream(round, [
                (
                  id: 'search-call',
                  name: 'web_search',
                  arguments: {
                    'query': 'vision-model official image input',
                  }
                ),
              ]);
            case 2:
              expect(
                  _toolReceipt(payload, 'search-call'), contains(_visionUrl));
              expect(_toolReceipt(payload, 'search-call'),
                  isNot(contains('Evidence ID:')));
              return _toolStream(round, [
                (
                  id: 'vision-call',
                  name: 'fetch_webpage',
                  arguments: {'url': _visionUrl}
                ),
                (
                  id: 'compatibility-call',
                  name: 'fetch_webpage',
                  arguments: {'url': _compatibilityUrl},
                ),
              ]);
            case 3:
              final visionReceipt = _toolReceipt(payload, 'vision-call');
              expect(visionReceipt, contains('Vision model accepts pictures'));
              expect(visionReceipt, contains(_visionUrl));
              visionEvidence = _evidenceId(visionReceipt);
              final compatibilityReceipt =
                  _toolReceipt(payload, 'compatibility-call');
              expect(compatibilityReceipt,
                  contains('This endpoint only accepts text input'));
              compatibilityEvidence = _evidenceId(compatibilityReceipt);
              expect(visionEvidence, isNot(compatibilityEvidence));
              return _toolStream(round, [
                (
                  id: 'report-call',
                  name: _submitTool,
                  arguments: {
                    'recommendations': [
                      _choice(evidenceIds: [visionEvidence]),
                    ],
                    'observations': [
                      _observation(visionEvidence, true),
                      _observation(compatibilityEvidence, false),
                      _observation(visionEvidence, true,
                          field: 'outputModalities.audio'),
                    ],
                  }
                ),
              ]);
            case 4:
              final receipt = _toolReceipt(payload, 'report-call');
              expect(receipt, contains(_submitTool));
              expect(receipt, isNot(contains('failed')));
              return _finalStream(
                  round, 'I recorded the recommendation and its sources.');
            default:
              fail('Unexpected planner round after the final text');
          }
        default:
          fail('Unexpected request in headless workflow');
      }
    });

    final result = await runModelRecommendation(
      repository: repository,
      provider: _provider,
      analyst: _analyst,
      purpose: 'Pick a chat model to review screenshots.',
      budget: _budget(maxPagesRead: 2),
      allowWebResearch: true,
      createClient: () => client,
    );

    expect(requests.take(3), [
      'GET models.example.org',
      'POST analyst.example.org',
      'POST api.tavily.com',
    ]);
    expect(requests.sublist(3), [
      'POST analyst.example.org',
      'GET docs.example.org',
      'GET docs.example.org',
      'POST analyst.example.org',
      'POST analyst.example.org',
    ]);
    expect(round, 4);
    expect(client.closed, isTrue);
    expect(result.report.status, ModelRecommendationStatus.complete);
    expect(result.report.searches, 1);
    expect(result.report.pagesRead, 2);
    expect(result.report.catalog.models, hasLength(90));

    final report = result.report.toJson();
    final sources = report['evidence'] as Map;
    expect(sources[visionEvidence]['url'], _visionUrl);
    expect(sources[visionEvidence]['excerpt'], contains('accepts pictures'));
    expect(sources[compatibilityEvidence]['url'], _compatibilityUrl);
    final observations = (report['observations'] as List).cast<Map>();
    expect(observations.map((item) => item['source']),
        everyElement('modelInterpretation'));
    expect(observations.map((item) => item['conflictingSources']),
        [true, true, null]);
    expect(observations[1]['conflictsWithCatalog'], isTrue);
    expect(observations.last['field'], 'outputModalities.audio');
    expect(observations.last['value'], isTrue);
    final vision = (report['models'] as List).first as Map;
    expect(vision['features']['inputModalities'], contains('image'));
    expect((report['recommendations'] as List).single['verificationRequired'],
        isTrue);
    expect(jsonEncode(report), isNot(contains('only-key')));
    expect(_settingsSnapshot(preferences), before);

    final saved = (await repository.getProviders()).single;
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
      'real harness accepts a diverse flat lineup after rejecting a repeated ID',
      () async {
    const lineup = [
      (id: 'gpt-6.3-astra', family: 'Astra', roles: ['primary', 'side']),
      (id: 'gpt-6.2-sol', family: 'Sol', roles: ['primary']),
      (id: 'gpt-6.1-terra', family: 'Terra', roles: ['side']),
      (id: 'gpt-6-luna', family: 'Luna', roles: ['side']),
      (id: 'gpt-6.3', family: 'GPT', roles: ['primary']),
      (id: 'gpt-6.2', family: 'GPT', roles: ['primary']),
      (id: 'gpt-6.1', family: 'GPT', roles: ['side']),
    ];
    final modelIds = lineup.map((choice) => choice.id).toList();
    final catalogIds = [
      ...modelIds.reversed,
      'gpt-6.3-2026-09-01',
      'gpt-6.2-preview',
      'text-embedding-example',
    ];
    final recommendations = [
      for (final choice in lineup)
        _choice(
          modelId: choice.id,
          family: choice.family,
          roles: choice.roles,
          reason: 'A distinct candidate in the provider catalog.',
        ),
    ];
    final before = _settingsSnapshot(preferences);
    var round = 0;
    final client = _AttemptClient((request) async {
      if (request.url.host == 'models.example.org') {
        return http.Response(
            jsonEncode({
              'data': [
                for (final id in catalogIds) {'id': id},
              ],
            }),
            200);
      }
      expect(request.url.host, 'analyst.example.org');
      final payload = _analystPayload(request);
      expect(_offeredTools(payload), [_submitTool]);
      switch (++round) {
        case 1:
          for (final id in catalogIds) {
            expect(request.body, contains(id));
          }
          return _toolStream(round, [
            (
              id: 'repeated-model',
              name: _submitTool,
              arguments: {
                'recommendations': [
                  {
                    ...recommendations.first,
                    'roles': ['primary']
                  },
                  {
                    ...recommendations.first,
                    'roles': ['side']
                  },
                ],
                'observations': [],
              },
            ),
          ]);
        case 2:
          expect(_toolReceipt(payload, 'repeated-model'),
              contains('invalid_model_recommendation'));
          return _toolStream(round, [
            (
              id: 'flat-lineup',
              name: _submitTool,
              arguments: {
                'recommendations': recommendations,
                'observations': [],
              },
            ),
          ]);
        case 3:
          expect(_toolReceipt(payload, 'flat-lineup'),
              isNot(contains('invalid_model_recommendation')));
          return _finalStream(round, 'I recorded the candidate lineup.');
        default:
          fail('Unexpected planner round after the final text');
      }
    });

    final result = await runModelRecommendation(
      repository: repository,
      provider: _provider,
      analyst: _analyst,
      purpose: 'Give me a selection across active model families and versions.',
      budget: _budget(maxRecommendations: 10),
      allowWebResearch: false,
      createClient: () => client,
    );

    expect(round, 3);
    expect(result.report.status, ModelRecommendationStatus.complete);
    expect(result.report.catalog.models.map((model) => model.id), catalogIds);
    final rows =
        (result.report.toJson()['recommendations'] as List).cast<Map>();
    expect(rows, [
      for (final choice in recommendations)
        {...choice, 'verificationRequired': true},
    ]);
    final actualIds = rows.map((row) => row['modelId']);
    expect(actualIds, modelIds);
    expect(actualIds.toSet(), hasLength(7));
    expect(_settingsSnapshot(preferences), before);
    expect(client.closed, isTrue);
  });

  test('a separate attempt cannot use evidence from an earlier report',
      () async {
    final before = _settingsSnapshot(preferences);
    var firstRound = 0;
    late String otherEvidence;
    final firstClient = _AttemptClient((request) async {
      switch (request.url.host) {
        case 'models.example.org':
          return _catalogResponse();
        case 'api.tavily.com':
          return _searchResponse([_visionUrl]);
        case 'docs.example.org':
          return _html('Read only within the first recommendation.');
        case 'analyst.example.org':
          final payload = _analystPayload(request);
          switch (++firstRound) {
            case 1:
              return _toolStream(firstRound, [
                (
                  id: 'search-first',
                  name: 'web_search',
                  arguments: {
                    'query': 'Vision model official docs.',
                  }
                ),
              ]);
            case 2:
              return _toolStream(firstRound, [
                (
                  id: 'read-first',
                  name: 'fetch_webpage',
                  arguments: {'url': _visionUrl}
                ),
              ]);
            case 3:
              otherEvidence = _evidenceId(_toolReceipt(payload, 'read-first'));
              return _toolStream(firstRound, [
                (
                  id: 'submit-first',
                  name: _submitTool,
                  arguments: {
                    'recommendations': [
                      _choice(evidenceIds: [otherEvidence])
                    ],
                    'observations': [],
                  }
                ),
              ]);
            case 4:
              expect(_toolReceipt(payload, 'submit-first'),
                  isNot(contains('failed')));
              return _finalStream(firstRound, 'First recommendation finished.');
            default:
              fail('Unexpected first attempt round');
          }
        default:
          fail('Unexpected network request');
      }
    });
    final first = await runModelRecommendation(
      repository: repository,
      provider: _provider,
      analyst: _analyst,
      purpose: 'First recommendation',
      budget: _budget(),
      allowWebResearch: true,
      createClient: () => firstClient,
    );
    expect(first.report.status, ModelRecommendationStatus.complete);
    expect((first.report.toJson()['evidence'] as Map).keys, [otherEvidence]);

    var nextRound = 0;
    final secondClient = _AttemptClient((request) async {
      switch (request.url.host) {
        case 'models.example.org':
          return _catalogResponse();
        case 'analyst.example.org':
          final payload = _analystPayload(request);
          expect(_offeredTools(payload), [_submitTool]);
          expect(request.body, isNot(contains('First recommendation')));
          expect(request.body, isNot(contains('Read only within the first')));
          switch (++nextRound) {
            case 1:
              return _toolStream(nextRound, [
                (
                  id: 'invalid-report',
                  name: _submitTool,
                  arguments: {
                    'recommendations': [
                      _choice(evidenceIds: [otherEvidence])
                    ],
                    'observations': [],
                  }
                ),
              ]);
            case 2:
              expect(_toolReceipt(payload, 'invalid-report'),
                  contains('invalid_model_recommendation'));
              return _finalStream(
                  nextRound, 'The supplied evidence could not be verified.');
            default:
              fail('Unexpected second attempt round');
          }
        default:
          fail('A no-research run should never call a web service');
      }
    });
    final second = await runModelRecommendation(
      repository: repository,
      provider: _provider,
      analyst: _analyst,
      purpose: 'Second recommendation',
      budget: _budget(),
      allowWebResearch: false,
      createClient: () => secondClient,
    );
    final secondReport = second.report.toJson();
    expect(second.report.status, ModelRecommendationStatus.incomplete);
    expect(secondReport['evidence'], isEmpty);
    expect(secondReport['recommendations'], isEmpty);
    expect(second.report.catalogRevision, isNot(first.report.catalogRevision));
    expect(_settingsSnapshot(preferences), before);
  });

  test('expired page read is replayed as failure and cannot add late evidence',
      () async {
    final latePage = Completer<http.Response>();
    var round = 0;
    final client = _AttemptClient((request) async {
      switch (request.url.host) {
        case 'models.example.org':
          return _catalogResponse();
        case 'api.tavily.com':
          return _searchResponse([_visionUrl]);
        case 'docs.example.org':
          return latePage.future;
        case 'analyst.example.org':
          final payload = _analystPayload(request);
          switch (++round) {
            case 1:
              return _toolStream(round, [
                (
                  id: 'search-timeout',
                  name: 'web_search',
                  arguments: {
                    'query': 'Vision model official interface.',
                  }
                ),
              ]);
            case 2:
              return _toolStream(round, [
                (
                  id: 'page-timeout',
                  name: 'fetch_webpage',
                  arguments: {'url': _visionUrl}
                ),
              ]);
            case 3:
              final receipt = _toolReceipt(payload, 'page-timeout');
              expect(receipt, contains('download_timeout'));
              expect(receipt, isNot(contains('Evidence ID:')));
              return _toolStream(round, [
                (
                  id: 'report-timeout',
                  name: _submitTool,
                  arguments: {
                    'recommendations': [_choice()],
                    'observations': [],
                  }
                ),
              ]);
            case 4:
              expect(_toolReceipt(payload, 'report-timeout'),
                  isNot(contains('failed')));
              return _finalStream(round, 'I used the known catalog data.');
            default:
              fail('Unexpected planner round after the final text');
          }
        default:
          fail('Unexpected network request');
      }
    });

    final result = await runModelRecommendation(
      repository: repository,
      provider: _provider,
      analyst: _analyst,
      purpose: 'Choose a model for image input.',
      budget: _budget(requestTimeout: const Duration(milliseconds: 300)),
      allowWebResearch: true,
      createClient: () => client,
    );
    final report = result.report.toJson();
    expect(result.report.status, ModelRecommendationStatus.budgetReached);
    expect(result.report.catalog.models, hasLength(90));
    expect(result.report.pagesRead, 1);
    expect(report['evidence'], isEmpty);
    expect(
        (report['recommendations'] as List).single['modelId'], 'vision-model');
    await client.aborts
        .singleWhere((entry) => entry.$1.toString() == _visionUrl)
        .$2
        .timeout(const Duration(seconds: 1));
    latePage.complete(_html('Late evidence ignored.'));
    await Future<void>.delayed(Duration.zero);
    expect(result.report.toJson()['evidence'], isEmpty);
    expect(client.closed, isTrue);
  });

  test('the task deadline cancels the active planner and preserves the catalog',
      () async {
    final lateAnswer = Completer<http.Response>();
    var requests = 0;
    final client = _AttemptClient((request) async {
      if (request.url.host == 'models.example.org') return _catalogResponse();
      expect(request.url.host, 'analyst.example.org');
      _analystPayload(request);
      requests++;
      return lateAnswer.future;
    });
    final result = await runModelRecommendation(
      repository: repository,
      provider: _provider,
      analyst: _analyst,
      purpose: 'Retain what the catalog knows.',
      budget: _budget(
        timeLimit: const Duration(milliseconds: 800),
        requestTimeout: const Duration(seconds: 2),
      ),
      allowWebResearch: false,
      createClient: () => client,
    );

    expect(requests, 1);
    expect(client.closed, isTrue);
    expect(result.report.status, ModelRecommendationStatus.budgetReached);
    expect(result.report.catalog.models, hasLength(90));
    expect(
        result.report.catalog.stopReason, LlmModelCatalogStopReason.complete);
    await client.aborts
        .singleWhere((entry) => entry.$1.host == 'analyst.example.org')
        .$2
        .timeout(const Duration(seconds: 1));

    lateAnswer.complete(_toolStream(1, [
      (
        id: 'late',
        name: _submitTool,
        arguments: {
          'recommendations': [_choice()],
          'observations': [],
        }
      ),
    ]));
    await Future<void>.delayed(Duration.zero);
    expect(result.report.toJson()['recommendations'], isEmpty);
  });

  test('the task deadline bounds settings reads before planner dispatch',
      () async {
    final blockedTools = Completer<Set<String>>();
    addTearDown(() => blockedTools.complete({}));
    final hangingRepository =
        _PendingPolicyRepository(preferences, blockedTools.future);
    final requests = <Uri>[];
    final client = _AttemptClient((request) async {
      requests.add(request.url);
      expect(request.url.host, 'models.example.org');
      return _catalogResponse();
    });

    final result = await runModelRecommendation(
      repository: hangingRepository,
      provider: _provider,
      analyst: _analyst,
      purpose: 'Choose a model under the time budget.',
      budget: _budget(
        timeLimit: const Duration(milliseconds: 500),
        requestTimeout: const Duration(milliseconds: 200),
      ),
      allowWebResearch: false,
      createClient: () => client,
    ).timeout(const Duration(seconds: 3));

    expect(hangingRepository.reads, 1);
    expect(requests.map((uri) => uri.host), ['models.example.org']);
    expect(result.report.status, ModelRecommendationStatus.budgetReached);
    expect(result.report.catalog.models, hasLength(90));
    expect(result.report.toJson()['recommendations'], isEmpty);
    expect(client.closed, isTrue);
  });
}

ModelRecommendationBudget _budget({
  int maxPagesRead = 1,
  int maxRecommendations = 3,
  Duration timeLimit = const Duration(seconds: 5),
  Duration requestTimeout = const Duration(seconds: 1),
}) =>
    ModelRecommendationBudget(
      timeLimit: timeLimit,
      requestTimeout: requestTimeout,
      maxCatalogPages: 2,
      maxSearches: 1,
      maxPagesRead: maxPagesRead,
      maxRecommendations: maxRecommendations,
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

http.Response _searchResponse(List<String> urls) => http.Response(
      jsonEncode({
        'results': [
          for (final url in urls)
            {
              'title': 'Model documentation',
              'url': url,
              'content': 'Model details'
            },
        ],
      }),
      200,
    );

http.Response _html(String text) => http.Response(
      '<html><title>Model documentation</title><main><p>$text</p></main></html>',
      200,
      headers: {'content-type': 'text/html; charset=utf-8'},
    );

Map<String, dynamic> _analystPayload(http.Request request) {
  expect(request.url.path, '/v1/chat/completions');
  expect(request.headers['Authorization'], 'Bearer analyst-only-key');
  expect(request.body, isNot(contains('only-key')));
  final payload = jsonDecode(request.body) as Map<String, dynamic>;
  expect(payload['model'], _analyst.model);
  return payload;
}

Iterable<String> _offeredTools(Map<String, dynamic> payload) =>
    (payload['tools'] as List)
        .map((tool) => tool['function']['name'] as String);

String _toolReceipt(Map<String, dynamic> payload, String callId) {
  final messages = (payload['messages'] as List).cast<Map>();
  final callIndex = messages.indexWhere((message) =>
      message['role'] == 'assistant' &&
      message['tool_calls'] is List &&
      (message['tool_calls'] as List).any((call) => call['id'] == callId));
  final receiptIndex = messages.indexWhere((message) =>
      message['role'] == 'tool' && message['tool_call_id'] == callId);
  expect(callIndex, greaterThanOrEqualTo(0),
      reason: 'Missing raw call $callId');
  expect(receiptIndex, greaterThan(callIndex),
      reason: 'Missing outcome for $callId');
  return messages[receiptIndex]['content'] as String;
}

String _evidenceId(String receipt) {
  final match = RegExp(r'Evidence ID: (web-\d+)').firstMatch(receipt);
  expect(match, isNotNull);
  return match!.group(1)!;
}

Map<String, Object?> _choice({
  String modelId = 'vision-model',
  String family = 'Vision',
  List<String> roles = const ['primary'],
  String reason = 'The catalog documents image input.',
  List<String> evidenceIds = const [],
}) =>
    {
      'modelId': modelId,
      'family': family,
      'roles': roles,
      'reason': reason,
      'evidenceIds': evidenceIds,
    };

Map<String, Object?> _observation(
  String source,
  bool value, {
  String field = 'inputModalities.image',
}) =>
    {
      'modelId': 'vision-model',
      'field': field,
      'value': value,
      'evidenceId': source,
    };

Map<String, Object?> _settingsSnapshot(SharedPreferences preferences) => {
      for (final key in preferences.getKeys()) key: preferences.get(key),
    };

typedef _NativeCall = ({
  String id,
  String name,
  Map<String, Object?> arguments
});

http.Response _toolStream(int round, List<_NativeCall> calls) =>
    _decisionStream(
      round,
      {
        'role': 'assistant',
        'tool_calls': [
          for (final (index, call) in calls.indexed)
            {
              'index': index,
              'id': call.id,
              'type': 'function',
              'function': {
                'name': call.name,
                'arguments': jsonEncode(call.arguments)
              },
            },
        ],
      },
      finishReason: 'tool_calls',
    );

http.Response _finalStream(int round, String content) => _decisionStream(
      round,
      {'role': 'assistant', 'content': content},
      finishReason: 'stop',
    );

http.Response _decisionStream(
  int round,
  Map<String, Object?> delta, {
  required String finishReason,
}) {
  final chunk = jsonEncode({
    'id': 'chatcmpl-headless-$round',
    'object': 'chat.completion.chunk',
    'created': 1,
    'model': _analyst.model,
    'choices': [
      {'index': 0, 'delta': delta, 'finish_reason': finishReason},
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

  final aborts = <(Uri, Future<void>)>[];
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    if (request case http.AbortableRequest(:final abortTrigger?)) {
      aborts.add((request.url, abortTrigger));
    }
    return super.send(request);
  }

  @override
  void close() {
    closed = true;
    super.close();
  }
}

class _PendingPolicyRepository extends AppSettingsRepository {
  _PendingPolicyRepository(super.preferences, this.blockedTools)
      : super(localDefaultsLoader: () async => null);

  final Future<Set<String>> blockedTools;
  int reads = 0;

  @override
  Future<Set<String>> getBlockedToolNames() {
    reads++;
    return blockedTools;
  }
}
