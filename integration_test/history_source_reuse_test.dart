import 'dart:io';

import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/agent/model_tool_call.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/agent/planner_tool_option.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/llm/base_llm.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/repositories/chat_turn_step_repository.dart';
import 'package:ai_chat/services/agent_planner_service.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/default_tool_adapters.dart';
import 'package:ai_chat/services/skills/skill_storage_service.dart';
import 'package:ai_chat/services/tool_call_service.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/services/tool_policy_service.dart';
import 'package:ai_chat/services/transcript_builder_service.dart';
import 'package:ai_chat/services/turn_harness.dart';
import 'package:ai_chat/services/turn_verifier.dart';
import 'package:ai_chat/tools/default_tool_runtime_registry.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

import '../test/fixtures/personal_task_worker_fixture.dart';

const _url = 'https://example.com/archive/release-brief';
const _title = '交付记录';
const _body = '本批次的核对编号是 ORCHARD-73。';
const _fetchCallId = 'first-fetch';
const _reuseCallId = 'reuse-saved-source';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a later turn reads a stored webpage result without refetching',
      (_) async {
    final filename =
        'history_source_${DateTime.now().microsecondsSinceEpoch}.db';
    final database = DatabaseHelper(databaseName: filename);
    final connection = await database.database;
    addTearDown(() async {
      await connection.close();
      await deleteDatabase(p.join(await getDatabasesPath(), filename));
    });
    final requests = <Uri>[];
    final client = MockClient((request) async {
      requests.add(request.url);
      expect(request.method, 'GET');
      expect(request.url.toString(), _url);
      return http.Response(
        '<html><head><title>$_title</title></head><body><p>$_body</p></body></html>',
        200,
        headers: const {'content-type': 'text/html; charset=utf-8'},
      );
    });
    addTearDown(client.close);
    final executor = ToolExecutor(
        chatStorage: database,
        webpageFetcher: buildDefaultWebpageFetcher(client: client));
    final settings = await createPersonalTaskFixtureSettings();
    final preferences = await SharedPreferences.getInstance();
    final policy = ToolPolicyService(repository: settings);
    final model = _SourceReplayModel();
    final turns = ChatTurnRepository(database);
    final steps = ChatTurnStepRepository(database);
    final events = ChatEventRepository(database);
    final skillDirectory =
        await Directory.systemTemp.createTemp('history-source-');
    addTearDown(() => skillDirectory.delete(recursive: true));

    final scope = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(database),
      sharedPreferencesProvider.overrideWithValue(preferences),
      appSettingsRepositoryProvider.overrideWithValue(settings),
      chatServiceProvider.overrideWithValue(ChatService(llm: model)),
      skillStorageServiceProvider.overrideWithValue(SkillStorageService(
          rootDirectoryProvider: () async => skillDirectory)),
      turnHarnessFactoryProvider.overrideWith((ref) => (groupId) {
            final registry = buildDefaultToolRuntimeRegistry(
              toolExecutor: executor,
              appSettingsRepository: settings,
            );
            return TurnHarness(
              plannerService: AgentPlannerService(
                llm: model,
                toolPolicyService: policy,
                availableTools: registry.getDefinitionsForPlatform('android'),
              ),
              turnRepository: turns,
              turnStepRepository: steps,
              eventRepository: events,
              transcriptBuilderService:
                  TranscriptBuilderService(eventRepository: events),
              turnVerifier: TurnVerifier(),
              toolCallService: ToolCallService(
                runtimeRegistry: registry,
                toolExecutor: executor,
                toolPolicyService: policy,
              ),
              chatStorage: database,
              sessionContextService: ref.read(sessionContextServiceProvider),
              followUpDispatchQueue:
                  ref.read(followUpDispatchQueueProvider(groupId)),
            );
          }),
    ]);
    addTearDown(scope.dispose);
    final group = ChatGroup(title: '交付资料');
    final groupId = await database.insertGroup(group);
    final runtime = await scope
        .read(sessionRuntimeConfigServiceProvider)
        .createDraftRuntime();
    scope.read(currentGroupProvider.notifier).state =
        group.copyWith(id: groupId);
    scope.read(currentSessionRuntimeConfigProvider.notifier).state =
        runtime.copyWith(groupId: groupId);
    final controller = scope.read(chatControllerProvider);

    await controller.sendMessage('先读一下这份交付记录：$_url');
    final first = (await database.getTurnsByGroup(groupId)).single;
    expect(first.status, ChatTurnStatus.completed, reason: first.errorMessage);
    expect(first.finalResponseText, '网页记录了本批次的核对安排。');
    final firstEvents = await events.listEventsByTurn(first.id!);
    expect(ChatEvent.firstInputMessageId(firstEvents, groupId), isNotNull);
    final fetched = firstEvents
        .singleWhere((event) => event.eventType == ChatEventType.toolResult);
    final fetchResult = ToolResult.fromJson(fetched.payloadJson!);
    expect(fetchResult.status, ToolExecutionStatus.success,
        reason: fetchResult.errorMessage);
    expect(fetchResult.providerCallId, _fetchCallId);
    expect(fetchResult.data['processedContent'], contains(_body));
    expect(requests, [Uri.parse(_url)]);

    await controller.sendMessage('沿用刚才读到的来源，核对编号是什么？');
    final completed = await database.getTurnsByGroup(groupId);
    expect(completed, hasLength(2));
    final second = completed.last;
    expect(second.status, ChatTurnStatus.completed,
        reason: second.errorMessage);
    final secondEvents = await events.listEventsByTurn(second.id!);
    final reused = ToolResult.fromJson(secondEvents
        .singleWhere((event) => event.eventType == ChatEventType.toolResult)
        .payloadJson!);
    expect(reused.toolName, 'search_chat_history');
    expect(reused.status, ToolExecutionStatus.success,
        reason: reused.errorMessage);
    expect(reused.providerCallId, _reuseCallId);
    expect(reused.data['range'], 'sources');
    final source = (reused.data['sources'] as List).single as Map;
    expect(source['sourceTurnId'], first.id);
    expect(source['retrievedAt'], fetched.createdAt.toUtc().toIso8601String());
    expect(source['url'], _url);
    expect(source['title'], _title);
    expect(source['excerpt'], contains(_body));
    expect(source['truncated'], isFalse);
    final secondStep = (await steps.listSteps(second.id!)).single;
    expect(secondStep.status, ChatTurnStepStatus.completed);
    expect(secondStep.toolArgsJson['sourceUrl'], _url);
    expect(second.finalResponseText, '先前读取的网页显示核对编号是 ORCHARD-73。');
    expect(
        secondEvents
            .singleWhere(
                (event) => event.eventType == ChatEventType.finalAnswer)
            .content,
        second.finalResponseText);
    expect(model.requestCount, 4);
    expect(requests, [Uri.parse(_url)]);

    (binding.reportData ??= {})['historySourceReuse'] = {'status': 'passed'};
    debugPrint('HISTORY_SOURCE_REUSE_PASSED');
  });
}

class _SourceReplayModel extends PersonalTaskFixtureModel {
  int _requestCount = 0;

  int get requestCount => _requestCount;

  @override
  Future<ModelTurnDecision?> planTurnDecision({
    required List<PlannerContextCarrier> carriers,
    required ChatTurnProviderStyle activeApiStyle,
    required bool currentTurnRunning,
    required ChatConfig config,
    required List<PlannerToolOption> availableTools,
    void Function(LlmRetryProgress progress)? onRetryScheduled,
  }) async {
    switch (_requestCount++) {
      case 0:
        expect(
            availableTools.map((tool) => tool.name), contains('fetch_webpage'));
        return _call('fetch_webpage', _fetchCallId, {'url': _url});
      case 1:
        expect(_outcome(carriers, _fetchCallId), contains(_body));
        return _answer('网页记录了本批次的核对安排。');
      case 2:
        expect(availableTools.map((tool) => tool.name),
            contains('search_chat_history'));
        return _call('search_chat_history', _reuseCallId,
            {'range': 'sources', 'sourceUrl': _url});
      case 3:
        final historical = _outcome(carriers, _reuseCallId);
        expect(historical, contains('Previously fetched sources'));
        expect(historical, contains(_url));
        final id = RegExp(r'编号是 ([A-Z]+-\d+)').firstMatch(historical)?.group(1);
        expect(id, 'ORCHARD-73');
        return _answer('先前读取的网页显示核对编号是 $id。');
      default:
        fail('Unexpected planner request');
    }
  }

  String _outcome(List<PlannerContextCarrier> carriers, String callId) =>
      carriers
          .whereType<SyntheticCarrier>()
          .singleWhere((carrier) =>
              carrier.role == SyntheticRole.toolResult &&
              carrier.toolCallId == callId)
          .content;

  ModelTurnDecision _call(String tool, String id, Map<String, dynamic> args) =>
      ModelTurnDecision(
        toolCalls: [
          ModelToolCall(
              toolName: tool, providerCallId: id, sequence: 0, arguments: args),
        ],
        assistantMessage: null,
        providerState: const {},
        isTerminal: false,
      );

  ModelTurnDecision _answer(String text) => ModelTurnDecision(
      toolCalls: const [],
      assistantMessage: text,
      providerState: const {},
      isTerminal: true);
}
