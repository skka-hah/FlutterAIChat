import 'dart:async';
import 'dart:convert';

import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/model_recommendation_recovery_repository.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/model_recommendation_controller.dart';
import 'package:ai_chat/services/model_recommendation_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _target = LlmProviderConfig(
  id: 'target',
  name: 'Target',
  baseUrl: 'https://target.example.org/v1/chat/completions',
  apiKey: 'target-private-token',
  apiStyle: ApiStyle.chatCompletions,
  models: [],
);

const _analyst = LlmProviderConfig(
  id: 'analyst',
  name: 'Analyst',
  baseUrl: 'https://analyst.example.org/v1/chat/completions',
  apiKey: 'analyst-private-token',
  apiStyle: ApiStyle.chatCompletions,
  models: [LlmProviderModel(id: 'working-model', name: 'Working model')],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SharedPreferences preferences;
  late AppSettingsRepository repository;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    preferences = await SharedPreferences.getInstance();
    repository = _settings(preferences);
    await repository.saveProvider(_target);
    await repository.saveProvider(_analyst);
  });

  test('restart restores an editable draft without replay or web consent',
      () async {
    await repository.saveAdditionalConfigValue(
      key: 'web_search.tavily_api_key',
      value: 'search-private-token',
    );
    final catalogRequested = Completer<void>();
    final pendingCatalog = Completer<http.Response>();
    final first = _controller(repository, createClient: () {
      return MockClient((request) async {
        expect(request.url.path, '/v1/models');
        final checkpoint = repository.recommendationRecovery.read(_target.id);
        expect(checkpoint?.purpose, 'Compare screenshot support');
        catalogRequested.complete();
        return pendingCatalog.future;
      });
    });
    var disposed = false;
    addTearDown(() {
      if (!disposed) first.dispose();
      if (!pendingCatalog.isCompleted) pendingCatalog.complete(_catalog());
    });
    final options = (await first.prepare(_target.id))!;
    final attempt = first.start(
      providerId: _target.id,
      analyst: options.analysts.single,
      purpose: 'Compare screenshot support',
      allowWebResearch: true,
    );
    await catalogRequested.future.timeout(const Duration(seconds: 2));
    expect((await first.prepare(_target.id))!.recoveredDraft, isNull);
    final key = preferences
        .getKeys()
        .singleWhere((key) => key.startsWith('model.recommendation.recovery.'));
    final snapshot = preferences.getString(key)!;
    final record = jsonDecode(snapshot) as Map;
    expect(
        record.keys,
        unorderedEquals([
          'revision',
          'purpose',
          'analystProviderId',
          'analystModelId',
        ]));
    expect(snapshot, isNot(contains('private-token')));
    expect(snapshot, isNot(contains('https://')));

    first.dispose();
    disposed = true;
    pendingCatalog.complete(_catalog());
    await attempt;
    expect(preferences.getString(key), snapshot);
    final storedValues = {
      for (final savedKey in preferences.getKeys())
        savedKey: preferences.get(savedKey)!,
    };
    SharedPreferences.setMockInitialValues(storedValues);
    final coldPreferences = await SharedPreferences.getInstance();
    final coldRepository = _settings(coldPreferences);
    var networkRequests = 0;
    final restarted = _controller(coldRepository, createClient: () {
      networkRequests++;
      fail('Recovery must not start a request');
    });
    addTearDown(restarted.dispose);

    final restored = (await restarted.prepare(_target.id))!.recoveredDraft!;
    expect(restarted.stateFor(_target.id).phase, ModelRecommendationPhase.idle);
    expect(restored.purpose, 'Compare screenshot support');
    expect(restored.analyst?.providerId, _analyst.id);
    expect(restored.analyst?.modelId, 'working-model');
    expect(restored.revision, record['revision']);
    expect((await restarted.prepare(_analyst.id))!.recoveredDraft, isNull);
    expect((await coldRepository.getProviderById(_target.id))!.models, isEmpty);
    expect(networkRequests, 0);

    await coldRepository.deleteProvider(_analyst.id);
    final missingAnalyst =
        (await restarted.prepare(_target.id))!.recoveredDraft!;
    expect(missingAnalyst.purpose, restored.purpose);
    expect(missingAnalyst.analyst, isNull);
    expect(
        await restarted.dismissRecovery(
            providerId: _target.id, revision: 'older'),
        isFalse);
    expect(
        await restarted.dismissRecovery(
          providerId: _target.id,
          revision: restored.revision,
        ),
        isTrue);
    expect((await restarted.prepare(_target.id))!.recoveredDraft, isNull);
    expect(networkRequests, 0);
  });

  test('explicit retry uses edited purpose and clears the settled checkpoint',
      () async {
    final previous = ModelRecommendationCheckpoint.start(
      purpose: 'Previous purpose',
      analystProviderId: _analyst.id,
      analystModelId: 'working-model',
    );
    await repository.saveModelRecommendationCheckpoint(_target.id, previous);
    await repository.saveAdditionalConfigValue(
      key: 'web_search.tavily_api_key',
      value: 'search-private-token',
    );
    final calls = <String>[];
    final controller = _controller(repository, createClient: () {
      return MockClient((request) async {
        calls.add(request.url.host);
        if (request.url.path == '/v1/models') return _catalog();
        expect(request.url.host, 'analyst.example.org');
        final payload = jsonDecode(request.body) as Map;
        final tools = payload['tools'] as List;
        expect(tools.map((tool) => tool['function']['name']),
            ['submit_model_recommendation']);
        expect(request.body, contains('Edited recommendation purpose'));
        expect(request.body, isNot(contains('Previous purpose')));
        return _answer();
      });
    });
    addTearDown(controller.dispose);
    final prepared = (await controller.prepare(_target.id))!;
    expect(prepared.recoveredDraft?.purpose, 'Previous purpose');
    expect(prepared.searchConfigured, isTrue);
    expect(calls, isEmpty);
    await controller.start(
      providerId: _target.id,
      analyst: prepared.recoveredDraft!.analyst!,
      purpose: 'Edited recommendation purpose',
      allowWebResearch: false,
    );
    expect(calls, ['target.example.org', 'analyst.example.org']);
    expect(
        controller.stateFor(_target.id).phase, ModelRecommendationPhase.ready);
    expect(repository.recommendationRecovery.read(_target.id), isNull);
  });

  test('deletion invalidates a queued checkpoint even if the ID is recreated',
      () async {
    final manager = AgentRunManager(maxConcurrentRuns: 1);
    final chat = Completer<AgentRunOutcome>();
    addTearDown(() {
      if (!chat.isCompleted) chat.complete(AgentRunOutcome.completed);
    });
    manager.start(groupId: 1, execute: (_) => chat.future);
    var requests = 0;
    final controller =
        _controller(repository, manager: manager, createClient: () {
      requests++;
      fail('A deleted attempt must not be dispatched');
    });
    addTearDown(controller.dispose);
    final analyst = (await controller.prepare(_target.id))!.analysts.single;
    final attempt = controller.start(
      providerId: _target.id,
      analyst: analyst,
      purpose: 'Intermittent task',
      allowWebResearch: false,
    );

    // This save queues behind the accepted task checkpoint on the same prefs.
    await _settings(preferences).saveProvider(_analyst);
    expect(repository.recommendationRecovery.read(_target.id), isNotNull);
    await _settings(preferences).deleteProvider(_target.id);
    await repository.saveProvider(_target);
    expect(repository.recommendationRecovery.read(_target.id), isNull);
    chat.complete(AgentRunOutcome.completed);
    await attempt;
    expect(controller.stateFor(_target.id).phase,
        ModelRecommendationPhase.failure);
    expect(requests, 0);
  });

  test('settlement and stale dismissal leave a superseding checkpoint intact',
      () async {
    final requested = Completer<void>();
    final pendingCatalog = Completer<http.Response>();
    final old = _controller(repository, createClient: () {
      return MockClient((request) async {
        if (request.url.path == '/v1/models') {
          requested.complete();
          return pendingCatalog.future;
        }
        return _answer();
      });
    });
    addTearDown(old.dispose);
    final analyst = (await old.prepare(_target.id))!.analysts.single;
    final attempt = old.start(
      providerId: _target.id,
      analyst: analyst,
      purpose: 'Old attempt',
      allowWebResearch: false,
    );
    await requested.future.timeout(const Duration(seconds: 2));
    final stale = repository.recommendationRecovery.read(_target.id)!;
    final current = ModelRecommendationCheckpoint.start(
      purpose: 'New attempt',
      analystProviderId: _analyst.id,
      analystModelId: 'working-model',
    );
    expect(
        await _settings(preferences).saveModelRecommendationCheckpoint(
          _target.id,
          current,
        ),
        isTrue);
    pendingCatalog.complete(_catalog());
    await attempt;
    expect(old.stateFor(_target.id).report, isNull);
    final restarted = _controller(repository, createClient: () {
      fail('Reading a checkpoint cannot start a request');
    });
    addTearDown(restarted.dispose);
    expect(
        await restarted.dismissRecovery(
          providerId: _target.id,
          revision: stale.revision,
        ),
        isFalse);
    final restored = (await restarted.prepare(_target.id))!.recoveredDraft!;
    expect(restored.revision, current.revision);
    expect(restored.purpose, 'New attempt');
  });
}

AppSettingsRepository _settings(SharedPreferences preferences) =>
    AppSettingsRepository(preferences, localDefaultsLoader: () async => null);

ModelRecommendationController _controller(
  AppSettingsRepository repository, {
  AgentRunManager? manager,
  required http.Client Function() createClient,
}) =>
    ModelRecommendationController(
      repository: repository,
      runManager: manager ?? AgentRunManager(maxConcurrentRuns: 1),
      budget: ModelRecommendationBudget(
        timeLimit: const Duration(seconds: 8),
        requestTimeout: const Duration(seconds: 3),
        maxCatalogPages: 1,
        maxSearches: 1,
        maxPagesRead: 1,
        maxRecommendations: 1,
      ),
      createClient: createClient,
    );

http.Response _catalog() => http.Response('{"data":[{"id":"candidate"}]}', 200);

http.Response _answer() {
  final chunk = jsonEncode({
    'id': 'recommendation-test',
    'object': 'chat.completion.chunk',
    'created': 1,
    'model': 'working-model',
    'choices': [
      {
        'index': 0,
        'delta': {'role': 'assistant', 'content': 'Catalog available.'},
        'finish_reason': 'stop',
      },
    ],
  });
  return http.Response('data: $chunk\n\ndata: [DONE]\n\n', 200,
      headers: {'content-type': 'text/event-stream'});
}
