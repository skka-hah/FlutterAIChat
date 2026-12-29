import 'dart:io';

import 'package:ai_chat/models/agent/model_tool_call.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/agent/planner_tool_option.dart';
import 'package:ai_chat/models/agent/read_only_subagent.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/models/llm/base_llm.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/providers/chat_dependency_providers.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/repositories/chat_turn_step_repository.dart';
import 'package:ai_chat/services/agent_planner_service.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_budget_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_discovery_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_host_adapters.dart';
import 'package:ai_chat/services/file_tools/file_tool_path_policy.dart';
import 'package:ai_chat/services/file_tools/file_tool_read_formatter.dart';
import 'package:ai_chat/services/file_tools/file_tool_root_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_session_guard.dart';
import 'package:ai_chat/services/read_only_subagent_runner.dart';
import 'package:ai_chat/services/tool_call_service.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/services/tool_policy_service.dart';
import 'package:ai_chat/services/transcript_builder_service.dart';
import 'package:ai_chat/services/turn_harness.dart';
import 'package:ai_chat/services/turn_verifier.dart';
import 'package:ai_chat/services/workspace/workspace_binding_service.dart';
import 'package:ai_chat/services/workspace/workspace_tool_host_adapters.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/tools/adapters/tool_host_adapters.dart';
import 'package:ai_chat/tools/core/tool_runtime_registry.dart';
import 'package:ai_chat/tools/handlers/delegate_readonly_tool_handler.dart';
import 'package:ai_chat/widgets/settings/chat_preferences_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('one slot delegates, verifies file scope, and resumes the parent',
      (tester) async {
    final temp = await Directory.systemTemp.createTemp('subagent-');
    addTearDown(() => temp.delete(recursive: true));
    final root = FileToolRootService(rootDirectory: temp);
    final workspace = WorkspaceBindingService().resolveWorkspaceId('trip');
    const dates = '/workspaces/trip/dates.txt';
    const prices = '/workspaces/trip/prices.txt';
    const transfer = '换乘 10:26';
    const ticket = '车票 78 元';
    for (final (filePath, content) in [(dates, transfer), (prices, ticket)]) {
      final file = root.resolveFile(filePath.substring(1));
      await file.parent.create(recursive: true);
      await file.writeAsString(content);
    }
    final pathPolicy = FileToolPathPolicy(rootService: root);
    final fileTools = FileToolHostAdapters(
        rootService: root,
        pathPolicy: pathPolicy,
        sessionGuard: FileToolSessionGuard(),
        budgetService: const FileToolBudgetService(),
        readFormatter: const FileToolReadFormatter(),
        discoveryService: FileToolDiscoveryService(
            rootService: root, pathPolicy: pathPolicy));
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final settings = AppSettingsRepository(preferences);
    await tester.pumpWidget(ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
          appSettingsRepositoryProvider.overrideWithValue(settings),
        ],
        child: MaterialApp(
            theme: AppTheme.light(),
            home: const Scaffold(
              body: SafeArea(child: ChatPreferencesPanel()),
            ))));
    await tester.pumpAndSettle();
    await tester.tap(find.text('子任务并行数'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('最多 1 个'));
    await tester.pumpAndSettle();
    final preference =
        (await settings.getAdditionalConfig())[readOnlySubagentParallelismKey];
    expect(preference, '1');
    final storage = WebChatStorage.inMemory();
    final group =
        await storage.insertGroup(ChatGroup(title: '出行', workspaceId: 'trip'));
    final manager = AgentRunManager(maxConcurrentRuns: 1);
    const model = LLMConfig(
        apiKey: '',
        apiUrl: 'https://localhost.invalid/v1',
        model: 'deterministic-planner',
        apiStyle: ApiStyle.chatCompletions);
    const privateParentText = 'should-never-appear-in-child-context';
    var children = 0;
    final delegate = DelegateReadonlyToolHandler(
        manager: manager,
        maxParallel: () async => resolveReadOnlySubagentParallelism(
            (await settings
                .getAdditionalConfig())[readOnlySubagentParallelismKey]),
        runChild: (context, child, task) {
          children++;
          expect(identical(context.localAgentExecution!.model, model), isTrue);
          expect(manager.mainTurnForGroup(group)?.turnId,
              context.localAgentExecution!.turnId);
          final allowedPath = task.paths.single;
          final expectValue = allowedPath == dates ? transfer : ticket;
          return runReadOnlySubagent(
            task: task,
            child: child,
            manager: manager,
            model: model,
            promptLocale: context.localAgentExecution!.locale,
            settingsRepository: settings,
            fileTools: fileTools,
            workspace: workspace,
            llm: _FeedbackPlanner((round, transcript, tools) {
              expect(tools, ['Read']);
              expect(transcript, isNot(contains(privateParentText)));
              if (allowedPath == dates && round == 0) {
                return _call('Read', 'scope-denied', {'file_path': prices});
              }
              if (allowedPath == dates && round == 1) {
                expect(transcript, isNot(contains(ticket)));
                expect(transcript, contains('Read failed'));
              }
              if (round <= (allowedPath == dates ? 1 : 0)) {
                return _call('Read', 'scoped-read', {'file_path': allowedPath});
              }
              expect(transcript, contains(expectValue));
              return _reply(expectValue);
            }),
          );
        });
    final tools = ToolRuntimeRegistry(handlers: [delegate]);
    final policy = ToolPolicyService(repository: settings);
    final events = ChatEventRepository(storage);
    final turns = ChatTurnRepository(storage);
    final planner = _FeedbackPlanner((round, transcript, offered) {
      expect(offered, contains('delegate_readonly'));
      if (round == 0) {
        return _call('delegate_readonly', 'delegate-1', {
          'tasks': [
            {
              'goal': '核对换乘时间',
              'paths': [dates]
            },
            {
              'goal': '核对票价',
              'paths': [prices]
            },
          ],
        });
      }
      expect(transcript, contains(transfer));
      expect(transcript, contains(ticket));
      expect(transcript, contains('Read source: $dates'));
      expect(transcript, contains('Read source: $prices'));
      expect(transcript, isNot(contains('scope-denied')));
      return _reply('$transfer，$ticket。');
    });
    final harness = TurnHarness(
        plannerService: AgentPlannerService(
            llm: planner,
            toolPolicyService: policy,
            availableTools: tools.getAllDefinitions()),
        turnRepository: turns,
        turnStepRepository: ChatTurnStepRepository(storage),
        eventRepository: events,
        transcriptBuilderService:
            TranscriptBuilderService(eventRepository: events),
        turnVerifier: TurnVerifier(),
        toolCallService: ToolCallService(
            toolExecutor: ToolExecutor(chatStorage: storage),
            runtimeRegistry: tools,
            toolPolicyService: policy,
            hostAdapters: ToolHostAdapters(
                fileTools: fileTools,
                workspace: WorkspaceToolHostAdapters(
                  resolveWorkspaceForGroup: (_) async => workspace,
                  ensureWorkspaceForLongLivedOutput: (_) async =>
                      WorkspaceTransitionResult(
                          workspace: workspace, workspaceChanged: false),
                ))),
        chatStorage: storage);
    final turn = ChatTurn(
        groupId: group,
        status: ChatTurnStatus.running,
        userInput: '分别读两份出行资料并交叉汇报。$privateParentText',
        providerStyle: ChatTurnProviderStyle.openaiChatCompletions,
        modelName: model.model);
    final turnId = await turns.createTurn(turn);
    final run = manager.start(
        groupId: group,
        execute: (run) async {
          run.bindTurn(turnId);
          await harness
              .runTurn(
                  turn: turn.copyWith(id: turnId),
                  config: ChatConfig(
                    systemPrompt: 'Check the requested files.',
                    runtimeConfigOverride: model,
                    run: run,
                  ))
              .drain<void>();
          return AgentRunOutcome.completed;
        })!;
    expect(await run.done.timeout(const Duration(seconds: 25)),
        AgentRunOutcome.completed);
    expect(children, 2);
    expect(planner.requests, 2);
    expect((await turns.getTurn(turnId))!.status, ChatTurnStatus.completed);
    final ledger = await events.listEventsByTurn(turnId);
    final result = ledger
        .singleWhere((event) => event.eventType == ChatEventType.toolResult);
    expect(result.payloadJson?['providerCallId'], 'delegate-1');
    expect(
        ledger
            .where((event) => event.eventType == ChatEventType.finalAnswer)
            .single
            .content,
        '$transfer，$ticket。');
    expect(manager.mainTurnForGroup(group), isNull);
    debugPrint(
        'Subagent Android check passed with one shared execution slot and two scoped reads');
  });
}

ModelTurnDecision _call(String name, String id, Map<String, dynamic> args) =>
    ModelTurnDecision(
        toolCalls: [
          ModelToolCall(
              toolName: name, providerCallId: id, sequence: 0, arguments: args)
        ],
        assistantMessage: null,
        providerState: const {},
        isTerminal: false);

ModelTurnDecision _reply(String answer) => ModelTurnDecision(
    toolCalls: const [],
    assistantMessage: answer,
    providerState: const {},
    isTerminal: true);

class _FeedbackPlanner extends BaseLLM {
  _FeedbackPlanner(this.respond);

  final ModelTurnDecision Function(
      int round, String transcript, List<String> tools) respond;
  int requests = 0;

  @override
  Map<String, dynamic> get config => const {};

  @override
  String getModelName(ChatConfig config) => 'deterministic-planner';

  @override
  Future<String> summarizeConversation(List<ChatMessage> messages) =>
      throw StateError('Unexpected summary');

  @override
  Future<ModelTurnDecision?> planTurnDecision({
    required List<PlannerContextCarrier> carriers,
    required ChatTurnProviderStyle activeApiStyle,
    required bool currentTurnRunning,
    required ChatConfig config,
    required List<PlannerToolOption> availableTools,
    void Function(LlmRetryProgress progress)? onRetryScheduled,
  }) async =>
      respond(
          requests++,
          carriers
              .whereType<SyntheticCarrier>()
              .map((item) => item.content)
              .join('\n'),
          availableTools.map((tool) => tool.name).toList());
}
