import 'dart:async';
import 'dart:convert';

import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/model_recommendation_controller.dart';
import 'package:ai_chat/services/model_recommendation_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _primary = LlmProviderConfig(
  id: 'primary',
  name: 'Primary',
  baseUrl: 'https://primary.example.org/v1/chat/completions',
  apiKey: 'primary-local-secret',
  apiStyle: ApiStyle.chatCompletions,
  models: [LlmProviderModel(id: 'existing', name: 'My alias')],
  sideModelId: 'existing',
);

const _other = LlmProviderConfig(
  id: 'other',
  name: 'Other',
  baseUrl: 'https://other.example.org/v1/chat/completions',
  apiKey: 'other-local-secret',
  apiStyle: ApiStyle.chatCompletions,
  models: [LlmProviderModel(id: 'analyst', name: 'Configured analyst')],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SharedPreferences preferences;
  late AppSettingsRepository repository;
  late AgentRunManager manager;
  late ModelRecommendationController controller;
  late List<String> calls;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    preferences = await SharedPreferences.getInstance();
    repository = AppSettingsRepository(preferences,
        localDefaultsLoader: () async => null);
    await repository.saveProvider(_primary);
    await repository.saveProvider(_other);
    manager = AgentRunManager(maxConcurrentRuns: 1);
    calls = [];
    controller = ModelRecommendationController(
      repository: repository,
      runManager: manager,
      budget: ModelRecommendationBudget(
        timeLimit: const Duration(seconds: 5),
        requestTimeout: const Duration(seconds: 1),
        maxCatalogPages: 1,
        maxSearches: 1,
        maxPagesRead: 1,
        maxRecommendations: 3,
      ),
      createClient: () => MockClient((request) async {
        calls.add('${request.method} ${request.url.host}');
        if (request.url.path == '/v1/models') {
          expect(request.headers['Authorization'],
              'Bearer ${request.url.host.startsWith('primary') ? _primary.apiKey : _other.apiKey}');
          return http.Response(
              jsonEncode({
                'data': [
                  {'id': 'recommended', 'name': 'Recommended model'},
                ],
              }),
              200);
        }
        expect(request.url.host, 'other.example.org');
        expect(request.headers['Authorization'], 'Bearer ${_other.apiKey}');
        expect(request.body, isNot(contains('local-secret')));
        final payload = jsonDecode(request.body) as Map<String, dynamic>;
        expect(payload['model'], 'analyst');
        final tools = payload['tools'] as List;
        expect(tools.map((tool) => tool['function']['name']),
            ['submit_model_recommendation']);
        return _answer();
      }),
    );
    addTearDown(controller.dispose);
  });

  test('prepares only saved compatible analysts and reports usable search',
      () async {
    final unavailable = LlmProviderConfig(
      id: 'invalid',
      name: 'Invalid connection',
      baseUrl: 'ftp://example.invalid',
      apiKey: 'unused',
      models: _other.models,
    );
    await repository.saveProvider(unavailable);
    final before = await controller.prepare(_primary.id);
    expect(before!.providerName, _primary.name);
    expect(before.selectedAnalyst?.modelId, 'existing');
    expect(
        before.analysts.map((item) => item.modelId), ['existing', 'analyst']);
    expect(before.searchConfigured, isFalse);
    expect((await controller.prepare(unavailable.id))?.connectionIssue,
        ModelRecommendationConnectionIssue.invalidAddress);

    await repository.saveAdditionalConfigValue(
      key: 'web_search.tavily_api_key',
      value: 'search-local-secret',
    );
    expect((await controller.prepare(_primary.id))!.searchConfigured, isTrue);
    await repository.addBlockedToolName('fetch_webpage');
    expect((await controller.prepare(_primary.id))!.searchConfigured, isFalse);
    expect(calls, isEmpty);
  });

  test('uses one shared slot and retains independent reports on reopening',
      () async {
    final completion = Completer<AgentRunOutcome>();
    addTearDown(() {
      if (!completion.isCompleted) {
        completion.complete(AgentRunOutcome.completed);
      }
    });
    final chat = manager.start(groupId: 7, execute: (_) => completion.future)!;
    final analyst = (await controller.prepare(_primary.id))!.analysts.last;
    final first = _start(controller, _primary.id, analyst);
    await _start(controller, _primary.id, analyst);
    final second = _start(controller, _other.id, analyst);
    await Future<void>.delayed(Duration.zero);
    expect(calls, isEmpty);
    expect(manager.mainTurnForGroup(7), same(chat));
    expect(controller.stateFor(_primary.id).phase,
        ModelRecommendationPhase.queued);
    expect(
        controller.stateFor(_other.id).phase, ModelRecommendationPhase.queued);

    completion.complete(AgentRunOutcome.completed);
    await Future.wait([first, second]).timeout(const Duration(seconds: 5));
    expect(calls, [
      'GET primary.example.org',
      'POST other.example.org',
      'GET other.example.org',
      'POST other.example.org',
    ]);
    final firstReport = controller.stateFor(_primary.id).report!;
    final secondReport = controller.stateFor(_other.id).report!;
    expect(firstReport.catalogRevision, isNot(secondReport.catalogRevision));
    expect(
        controller.stateFor(_primary.id).phase, ModelRecommendationPhase.ready);
    expect(
        (await controller.prepare(_primary.id))!.providerName, _primary.name);
    expect(controller.stateFor(_primary.id).report, same(firstReport));
    expect((await repository.getProviderById(_primary.id))!.models.single.name,
        'My alias');
  });

  test('cancelled queued recommendation preserves inputs without dispatching',
      () async {
    final completion = Completer<AgentRunOutcome>();
    final chat = manager.start(groupId: 7, execute: (_) => completion.future)!;
    addTearDown(() {
      if (!completion.isCompleted) {
        completion.complete(AgentRunOutcome.completed);
      }
    });
    final analyst = (await controller.prepare(_primary.id))!.analysts.last;
    final recommendation = _start(controller, _primary.id, analyst);
    expect(controller.stateFor(_primary.id).phase,
        ModelRecommendationPhase.queued);
    final stopped = controller.stop(_primary.id);
    expect(controller.stateFor(_primary.id).phase,
        ModelRecommendationPhase.stopping);
    expect(await stopped, isTrue);
    await recommendation;

    expect(
        controller.stateFor(_primary.id).phase, ModelRecommendationPhase.idle);
    expect((await controller.prepare(_primary.id))?.recoveredDraft?.analyst,
        analyst);
    expect(manager.mainTurnForGroup(7), same(chat));
    expect(chat.isCancellationRequested, isFalse);
    completion.complete(AgentRunOutcome.completed);
    await chat.done;
    expect(calls, isEmpty);
  });

  test('stopping a running recommendation discards its late catalog result',
      () async {
    final requested = Completer<void>();
    final pendingCatalog = Completer<http.Response>();
    final slow = ModelRecommendationController(
      repository: repository,
      runManager: manager,
      createClient: () => MockClient((request) {
        expect(request.url.path, '/v1/models');
        requested.complete();
        return pendingCatalog.future;
      }),
    );
    addTearDown(slow.dispose);
    final analyst = (await slow.prepare(_primary.id))!.analysts.last;
    final recommendation = slow.start(
      providerId: _primary.id,
      analyst: analyst,
      purpose: 'Compare screenshot support',
      allowWebResearch: false,
    );
    await requested.future.timeout(const Duration(seconds: 2));
    expect(slow.stateFor(_primary.id).phase, ModelRecommendationPhase.running);
    final stopped = slow.stop(_primary.id);
    expect(slow.stateFor(_primary.id).phase, ModelRecommendationPhase.stopping);
    final reopening = slow.prepare(_primary.id);
    pendingCatalog
        .complete(http.Response('{"data":[{"id":"late-model"}]}', 200));
    expect(await stopped, isTrue);
    await recommendation;
    expect(slow.stateFor(_primary.id).phase, ModelRecommendationPhase.idle);
    expect(slow.stateFor(_primary.id).report, isNull);
    final recovered = (await reopening)?.recoveredDraft;
    expect(recovered?.purpose, 'Compare screenshot support');
    expect(recovered?.analyst, analyst);
  });

  test('only applies active catalog picks and preserves concurrent additions',
      () async {
    final analyst = (await controller.prepare(_primary.id))!.analysts.last;
    await _start(controller, _primary.id, analyst);
    await _start(controller, _other.id, analyst);
    final primaryRevision =
        controller.stateFor(_primary.id).report!.catalogRevision;
    final otherRevision =
        controller.stateFor(_other.id).report!.catalogRevision;

    expect(
        await controller.apply(
          providerId: _primary.id,
          catalogRevision: otherRevision,
          selectedModelIds: ['recommended'],
        ),
        ModelRecommendationApplyResult.stale);
    expect(
        await controller.apply(
          providerId: _primary.id,
          catalogRevision: primaryRevision,
          selectedModelIds: ['made-up'],
        ),
        ModelRecommendationApplyResult.invalidSelection);

    final outcomes = await Future.wait([
      controller.apply(
        providerId: _primary.id,
        catalogRevision: primaryRevision,
        selectedModelIds: ['recommended'],
      ),
      controller.apply(
        providerId: _other.id,
        catalogRevision: otherRevision,
        selectedModelIds: ['recommended'],
      ),
    ]);
    expect(outcomes, everyElement(ModelRecommendationApplyResult.applied));
    final providers = await repository.getProviders();
    expect(providers.map((provider) => provider.models.last.id),
        ['recommended', 'recommended']);
    expect(providers.first.models.first.name, 'My alias');
    expect(providers.first.sideModelId, 'existing');
    expect((await repository.getSelectionState()).selectedModelId, 'existing');
    expect(
        await controller.apply(
          providerId: _primary.id,
          catalogRevision: primaryRevision,
          selectedModelIds: ['recommended'],
        ),
        ModelRecommendationApplyResult.noChanges);
  });

  test(
      'queued settings changes invalidate old drafts without restoring providers',
      () async {
    final analyst = (await controller.prepare(_primary.id))!.analysts.last;
    await _start(controller, _primary.id, analyst);
    await _start(controller, _other.id, analyst);
    final primaryRevision =
        controller.stateFor(_primary.id).report!.catalogRevision;
    final otherRevision =
        controller.stateFor(_other.id).report!.catalogRevision;
    final secondRepository = AppSettingsRepository(preferences,
        localDefaultsLoader: () async => null);

    final rename = secondRepository.saveProvider(LlmProviderConfig(
      id: _primary.id,
      name: 'New provider label',
      apiKey: 'new-private-key',
      baseUrl: _primary.baseUrl,
      models: _primary.models,
    ));
    final delete = secondRepository.deleteProvider(_other.id);
    final primaryApply = controller.apply(
      providerId: _primary.id,
      catalogRevision: primaryRevision,
      selectedModelIds: ['recommended'],
    );
    final otherApply = controller.apply(
      providerId: _other.id,
      catalogRevision: otherRevision,
      selectedModelIds: ['recommended'],
    );

    await Future.wait([rename, delete]);
    expect(await primaryApply, ModelRecommendationApplyResult.stale);
    expect(await otherApply, ModelRecommendationApplyResult.stale);
    final saved = (await repository.getProviders()).single;
    expect(saved.name, 'New provider label');
    expect(saved.models.single.id, 'existing');
  });
}

Future<void> _start(
  ModelRecommendationController controller,
  String providerId,
  ModelRecommendationAnalyst analyst,
) =>
    controller.start(
      providerId: providerId,
      analyst: analyst,
      purpose: 'Choose a chat model',
      allowWebResearch: false,
    );

http.Response _answer() {
  final chunk = jsonEncode({
    'id': 'test-analyst-reply',
    'object': 'chat.completion.chunk',
    'created': 1,
    'model': 'analyst',
    'choices': [
      {
        'index': 0,
        'delta': {'role': 'assistant', 'content': 'The catalog is available.'},
        'finish_reason': 'stop',
      },
    ],
  });
  return http.Response('data: $chunk\n\ndata: [DONE]\n\n', 200,
      headers: {'content-type': 'text/event-stream'});
}
