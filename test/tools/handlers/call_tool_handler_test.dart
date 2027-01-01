@Tags(['unit'])
library;

import 'dart:convert';

import 'package:ai_chat/models/agent/agent_loop_limits.dart';
import 'package:ai_chat/models/agent/model_tool_call.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/mcp/remote_mcp_server.dart';
import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/repositories/chat_turn_step_repository.dart';
import 'package:ai_chat/services/agent_planner_service.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/mcp/remote_mcp_client.dart';
import 'package:ai_chat/services/mcp/remote_mcp_manager.dart';
import 'package:ai_chat/services/tool_call_service.dart';
import 'package:ai_chat/services/tool_executor.dart' show ToolExecutor;
import 'package:ai_chat/services/tool_failure_guard.dart';
import 'package:ai_chat/services/tool_orchestrator_service.dart';
import 'package:ai_chat/services/tool_policy_service.dart';
import 'package:ai_chat/services/transcript_builder_service.dart';
import 'package:ai_chat/services/turn_harness.dart';
import 'package:ai_chat/services/turn_verifier.dart';
import 'package:ai_chat/services/web_lookup_budget.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:ai_chat/tools/core/tool_argument_log.dart';
import 'package:ai_chat/tools/default_tool_runtime_registry.dart';
import 'package:ai_chat/tools/handlers/call_tool_handler.dart';
import 'package:ai_chat/tools/handlers/tool_search_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../testing/testing.dart';

void main() {
  group('CallToolHandler & ToolOrchestratorService unwrapping', () {
    Future<AppSettingsRepository> createSettings() async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      return AppSettingsRepository(prefs, localDefaultsLoader: () async => null);
    }

    test('validates wrapper arguments and rejects recursive/unknown/UI targets',
        () async {
      final settings = await createSettings();
      final policy = ToolPolicyService(repository: settings);
      final registry = buildDefaultToolRuntimeRegistry(
        toolExecutor: ToolExecutor(chatStorage: FakeChatStorage()),
        enableDeferredToolDiscovery: true,
        toolPolicyService: policy,
        runtimePlatformProvider: () => 'web',
      );
      final orchestrator = ToolOrchestratorService(
        runtimeRegistry: registry,
        toolPolicyService: policy,
      );

      Future<ToolPreparationResult> invoke(
        Map<String, dynamic> args, {
        ToolOrchestratorService? target,
      }) =>
          (target ?? orchestrator).executeToolInvocation(
            groupId: 1,
            invocation: ToolInvocation(
              toolName: CallToolHandler.toolName,
              arguments: args,
              status: ToolInvocationStatus.running,
              summary: 'call_tool',
              requiresConfirmation: false,
              providerCallId: 'call_test',
            ),
          );

      // Recursive call_tool rejected.
      final recursive = await invoke({'name': 'call_tool', 'arguments': {}});
      expect(recursive.toolResult?.status, ToolExecutionStatus.failure);
      expect(recursive.toolResult?.errorMessage, 'invalid_deferred_tool_name');

      // Recursive tool_search rejected.
      final recursiveSearch =
          await invoke({'name': 'tool_search', 'arguments': {}});
      expect(recursiveSearch.toolResult?.errorMessage,
          'invalid_deferred_tool_name');

      // Non-map arguments rejected.
      final badArgs =
          await invoke({'name': 'share_result', 'arguments': 'not-a-map'});
      expect(
          badArgs.toolResult?.errorMessage, 'invalid_deferred_tool_arguments');

      // Unknown tool rejected.
      final unknown = await invoke({'name': 'no_such_tool', 'arguments': {}});
      expect(unknown.toolResult?.errorMessage, 'deferred_tool_not_found');

      // Unsupported platform tool rejected (list_calendar_events is android/ios only).
      final wrongPlatform =
          await invoke({'name': 'list_calendar_events', 'arguments': {}});
      expect(wrongPlatform.toolResult?.errorMessage, 'deferred_tool_not_found');

      // User interaction tool (ask_user_question) cannot be invoked via call_tool.
      final uiTool = await invoke({
        'name': 'ask_user_question',
        'arguments': {'questions': []},
      });
      expect(uiTool.toolResult?.errorMessage, 'deferred_tool_not_callable');

      // Invalid target arguments fail validation before prompting for confirmation.
      final androidOrchestrator = ToolOrchestratorService(
        runtimeRegistry: buildDefaultToolRuntimeRegistry(
          toolExecutor: ToolExecutor(chatStorage: FakeChatStorage()),
          enableDeferredToolDiscovery: true,
          toolPolicyService: policy,
          runtimePlatformProvider: () => 'android',
        ),
        toolPolicyService: policy,
      );
      final invalidTargetArgs = await invoke(
        {'name': 'create_calendar_event', 'arguments': {'title': ''}},
        target: androidOrchestrator,
      );
      expect(invalidTargetArgs.toolInvocation?.requiresConfirmation, isFalse);
      expect(invalidTargetArgs.toolResult?.status, ToolExecutionStatus.failure);
      expect(invalidTargetArgs.toolResult?.toolName, 'create_calendar_event');
      expect(invalidTargetArgs.toolResult?.errorMessage, 'invalid_title');
    });

    test(
        'enforces target policy, normalizes arguments before confirmation, and preserves providerCallId across TurnHarness approval',
        () async {
      final settings = await createSettings();
      final storage = WebChatStorage.inMemory();
      final groupId = await storage.insertGroup(ChatGroup(title: 'Deferred'));
      final turnRepo = ChatTurnRepository(storage);
      final stepRepo = ChatTurnStepRepository(storage);
      final eventRepo = ChatEventRepository(storage);
      final createdEvents = <Map<String, Object?>>[];

      final executor = ToolExecutor(
        chatStorage: storage,
        calendarEventCreator: ({
          required title,
          required startAt,
          endAt,
          location,
          notes,
        }) async {
          createdEvents.add({
            'title': title,
            'startAt': startAt,
            'location': location,
          });
          return ToolResult(
            toolName: 'create_calendar_event',
            status: ToolExecutionStatus.success,
            summary: '已创建日历事件：$title',
            data: {
              'title': title,
              'startAt': startAt,
              'launchStatus': 'created',
              'createdItemId': 'evt_1',
            },
          );
        },
      );
      final policy = ToolPolicyService(repository: settings);
      final registry = buildDefaultToolRuntimeRegistry(
        toolExecutor: executor,
        enableDeferredToolDiscovery: true,
        toolPolicyService: policy,
        runtimePlatformProvider: () => 'android',
      );

      final turn = ChatTurn(
        groupId: groupId,
        status: ChatTurnStatus.running,
        providerStyle: ChatTurnProviderStyle.openaiChatCompletions,
        userInput: '帮我安排明天上午 10 点的站会',
      );
      final turnId = await turnRepo.createTurn(turn);

      var round = 0;
      final llm = FakeBaseLLM(
        modelName: 'deferred-test-planner',
        onPlanTurnDecision: (call) async {
          if (round == 0) {
            round++;
            // Deferred tools are omitted from wire tools[], while tool_search
            // and call_tool are eagerly declared.
            final wireNames = call.availableTools.map((t) => t.name).toList();
            expect(wireNames, containsAll(['tool_search', 'call_tool']));
            expect(wireNames, isNot(contains('create_calendar_event')));
            return const ModelTurnDecision(
              toolCalls: [
                ModelToolCall(
                  providerCallId: 'call_search_1',
                  toolName: ToolSearchToolHandler.toolName,
                  sequence: 0,
                  arguments: {'query': 'calendar event'},
                ),
              ],
              assistantMessage: null,
              providerState: {},
              isTerminal: false,
            );
          }
          if (round == 1) {
            round++;
            return const ModelTurnDecision(
              toolCalls: [
                ModelToolCall(
                  providerCallId: 'call_deferred_cal_1',
                  toolName: CallToolHandler.toolName,
                  sequence: 0,
                  arguments: {
                    'name': 'create_calendar_event',
                    'arguments': {
                      'title': '  Daily Standup  ',
                      'startAt': '2026-05-02T10:00:00',
                      'location': 'Room A',
                    },
                  },
                ),
              ],
              assistantMessage: null,
              providerState: {},
              isTerminal: false,
            );
          }
          round++;
          return const ModelTurnDecision(
            toolCalls: [],
            assistantMessage: '已为您创建明天上午 10 点的 Daily Standup。',
            providerState: {},
            isTerminal: true,
          );
        },
      );

      final harness = TurnHarness(
        plannerService: AgentPlannerService(
          llm: llm,
          toolPolicyService: policy,
          availableTools: registry.getDefinitionsForPlatform('android'),
        ),
        turnRepository: turnRepo,
        turnStepRepository: stepRepo,
        eventRepository: eventRepo,
        transcriptBuilderService:
            TranscriptBuilderService(eventRepository: eventRepo),
        turnVerifier: TurnVerifier(),
        toolCallService: ToolCallService(
          runtimeRegistry: registry,
          toolExecutor: executor,
          toolPolicyService: policy,
        ),
        chatStorage: storage,
      );

      final runManager = AgentRunManager();
      final run1 = runManager.start(
        groupId: groupId,
        execute: (activeRun) async {
          activeRun.bindTurn(turnId);
          await harness
              .runTurn(
                turn: turn.copyWith(id: turnId),
                config: ChatConfig(
                  systemPrompt: '',
                  run: activeRun,
                  runtimeConfigOverride: const LLMConfig(
                    apiKey: 'k',
                    apiUrl: 'https://example.com/v1',
                    model: 'test-model',
                  ),
                ),
              )
              .drain<void>();
          return AgentRunOutcome.suspended;
        },
      )!;
      expect(await run1.done, AgentRunOutcome.suspended);

      // Turn suspended with target tool's confirmation payload and original providerCallId.
      final suspendedTurn = await turnRepo.getTurn(turnId);
      expect(suspendedTurn?.status, ChatTurnStatus.awaitingToolConfirmation);
      expect(createdEvents, isEmpty);

      final eventsBeforeResume = await eventRepo.listEventsByTurn(turnId);
      final confirmationEvent = eventsBeforeResume.singleWhere(
        (e) => e.eventType == ChatEventType.assistantToolConfirmation,
      );
      final pendingInvocation =
          ToolInvocation.fromJson(confirmationEvent.payloadJson!);
      expect(pendingInvocation.toolName, 'create_calendar_event');
      expect(pendingInvocation.arguments['title'], 'Daily Standup');
      expect(pendingInvocation.providerCallId, 'call_deferred_cal_1');
      expect(pendingInvocation.stepId, isNotNull);

      // Approve and resume: executes target tool and settles transcript with original providerCallId.
      final run2 = runManager.resume(
        groupId: groupId,
        turnId: turnId,
        execute: (activeRun) async {
          await harness
              .resumeAfterConfirmation(
                turnId: turnId,
                invocation: pendingInvocation,
                config: ChatConfig(
                  systemPrompt: '',
                  run: activeRun,
                  runtimeConfigOverride: const LLMConfig(
                    apiKey: 'k',
                    apiUrl: 'https://example.com/v1',
                    model: 'test-model',
                  ),
                ),
              )
              .drain<void>();
          return AgentRunOutcome.completed;
        },
      )!;
      expect(await run2.done, AgentRunOutcome.completed);

      expect(createdEvents, hasLength(1));
      expect(createdEvents.single['title'], 'Daily Standup');
      final eventsAfterResume = await eventRepo.listEventsByTurn(turnId);
      final calResultEvent = eventsAfterResume.singleWhere(
        (e) =>
            e.eventType == ChatEventType.toolResult &&
            e.payloadJson?['providerCallId'] == 'call_deferred_cal_1',
      );
      expect(calResultEvent.payloadJson?['toolName'], 'create_calendar_event');
      expect((await turnRepo.getTurn(turnId))?.status, ChatTurnStatus.completed);
    });

    Future<
        ({
          RemoteMcpManager manager,
          RemoteMcpServerConfig saved,
          _StubMcpBackend serverMock,
          ChatTurnRepository turnRepo,
          ChatEventRepository eventRepo,
          TurnHarness harness,
          AgentRunManager runManager,
          int groupId,
          int turnId,
          String destructiveToolName,
          ToolInvocation pending,
        })> startDestructiveMcpCall({
      required String providerCallId,
    }) async {
      final settings = await createSettings();
      final serverMock = _StubMcpBackend(
        tools: const [
          {
            'name': 'delete_ticket',
            'title': 'Delete Ticket',
            'description': 'Permanently deletes a ticket.',
            'inputSchema': {
              'type': 'object',
              'properties': {
                'key': {'type': 'string'},
              },
              'required': ['key'],
            },
            'annotations': {'destructiveHint': true},
          },
        ],
      );
      final manager = RemoteMcpManager(
        settings: settings,
        createClient: ({required endpoint, required authHeaders}) =>
            RemoteMcpClient(
          endpoint: endpoint,
          authHeaders: authHeaders,
          client: serverMock.client,
        ),
      );
      addTearDown(manager.dispose);

      final saved = await manager.saveAndConnectServer(
        name: 'Issue Tracker',
        endpointUrl: 'https://tracker.example.com/mcp',
        authMode: RemoteMcpAuthMode.none,
      );
      final destructiveToolName = saved.runtimeToolNameFor('delete_ticket');

      final storage = WebChatStorage.inMemory();
      final groupId = await storage.insertGroup(ChatGroup(title: 'MCP Call'));
      final turnRepo = ChatTurnRepository(storage);
      final stepRepo = ChatTurnStepRepository(storage);
      final eventRepo = ChatEventRepository(storage);
      final turn = ChatTurn(
        groupId: groupId,
        status: ChatTurnStatus.running,
        providerStyle: ChatTurnProviderStyle.openaiChatCompletions,
        userInput: '删除 PROJ-9',
      );
      final turnId = await turnRepo.createTurn(turn);

      final handlers = manager.buildToolHandlers();
      final handlersByName = {for (final h in handlers) h.runtimeToolName: h};
      final policy = ToolPolicyService(
        repository: settings,
        isDynamicToolAvailable: (name) async =>
            await handlersByName[name]?.isAvailable() ?? false,
      );
      final executor = ToolExecutor(chatStorage: storage);
      final registry = buildDefaultToolRuntimeRegistry(
        toolExecutor: executor,
        remoteMcpHandlers: handlers,
        enableDeferredToolDiscovery: true,
        toolPolicyService: policy,
        runtimePlatformProvider: () => 'android',
      );

      var round = 0;
      final llm = FakeBaseLLM(
        modelName: 'mcp-call-tool-planner',
        onPlanTurnDecision: (call) async {
          if (round++ == 0) {
            expect(
              call.availableTools.map((t) => t.name),
              isNot(contains(destructiveToolName)),
            );
            return ModelTurnDecision(
              toolCalls: [
                ModelToolCall(
                  providerCallId: providerCallId,
                  toolName: CallToolHandler.toolName,
                  sequence: 0,
                  arguments: {
                    'name': destructiveToolName,
                    'arguments': const {'key': 'PROJ-9'},
                  },
                ),
              ],
              assistantMessage: null,
              providerState: const {},
              isTerminal: false,
            );
          }
          return const ModelTurnDecision(
            toolCalls: [],
            assistantMessage: '处理完成。',
            providerState: {},
            isTerminal: true,
          );
        },
      );

      final harness = TurnHarness(
        plannerService: AgentPlannerService(
          llm: llm,
          toolPolicyService: policy,
          availableTools: registry.getDefinitionsForPlatform('android'),
        ),
        turnRepository: turnRepo,
        turnStepRepository: stepRepo,
        eventRepository: eventRepo,
        transcriptBuilderService:
            TranscriptBuilderService(eventRepository: eventRepo),
        turnVerifier: TurnVerifier(),
        toolCallService: ToolCallService(
          runtimeRegistry: registry,
          toolExecutor: executor,
          toolPolicyService: policy,
        ),
        chatStorage: storage,
      );

      final runManager = AgentRunManager();
      final run1 = runManager.start(
        groupId: groupId,
        execute: (activeRun) async {
          activeRun.bindTurn(turnId);
          await harness
              .runTurn(
                turn: turn.copyWith(id: turnId),
                config: ChatConfig(
                  systemPrompt: '',
                  run: activeRun,
                  runtimeConfigOverride: const LLMConfig(
                    apiKey: 'k',
                    apiUrl: 'https://example.com/v1',
                    model: 'test-model',
                  ),
                ),
              )
              .drain<void>();
          return AgentRunOutcome.suspended;
        },
      )!;
      expect(await run1.done, AgentRunOutcome.suspended);

      final confirmEvent = (await eventRepo.listEventsByTurn(turnId))
          .singleWhere(
              (e) => e.eventType == ChatEventType.assistantToolConfirmation);
      final pending = ToolInvocation.fromJson(confirmEvent.payloadJson!);
      expect(pending.toolName, destructiveToolName);
      expect(pending.providerCallId, providerCallId);

      return (
        manager: manager,
        saved: saved,
        serverMock: serverMock,
        turnRepo: turnRepo,
        eventRepo: eventRepo,
        harness: harness,
        runManager: runManager,
        groupId: groupId,
        turnId: turnId,
        destructiveToolName: destructiveToolName,
        pending: pending,
      );
    }

    test(
        'enforces MCP bound explicit approval and revokes stale call_tool approval on server disconnect',
        () async {
      final ctx = await startDestructiveMcpCall(
        providerCallId: 'call_mcp_del_1',
      );
      await ctx.manager.disconnectServer(ctx.saved.id);

      final run2 = ctx.runManager.resume(
        groupId: ctx.groupId,
        turnId: ctx.turnId,
        execute: (activeRun) async {
          await ctx.harness
              .resumeAfterConfirmation(
                turnId: ctx.turnId,
                invocation: ctx.pending,
                config: ChatConfig(
                  systemPrompt: '',
                  run: activeRun,
                  runtimeConfigOverride: const LLMConfig(
                    apiKey: 'k',
                    apiUrl: 'https://example.com/v1',
                    model: 'test-model',
                  ),
                ),
              )
              .drain<void>();
          return AgentRunOutcome.completed;
        },
      )!;
      expect(await run2.done, AgentRunOutcome.completed);

      expect(ctx.serverMock.calledTools, isEmpty);
      final toolErrors = (await ctx.eventRepo.listEventsByTurn(ctx.turnId))
          .where((e) => e.eventType == ChatEventType.toolError)
          .toList();
      expect(toolErrors, hasLength(1));
      expect(toolErrors.single.payloadJson?['errorMessage'], 'tool_blocked');
      expect(toolErrors.single.payloadJson?['providerCallId'], 'call_mcp_del_1');
    });

    test(
        'executes destructive MCP tool via call_tool after explicit user approval while connected',
        () async {
      final ctx = await startDestructiveMcpCall(
        providerCallId: 'call_mcp_del_ok',
      );

      final run2 = ctx.runManager.resume(
        groupId: ctx.groupId,
        turnId: ctx.turnId,
        execute: (activeRun) async {
          await ctx.harness
              .resumeAfterConfirmation(
                turnId: ctx.turnId,
                invocation: ctx.pending,
                config: ChatConfig(
                  systemPrompt: '',
                  run: activeRun,
                  runtimeConfigOverride: const LLMConfig(
                    apiKey: 'k',
                    apiUrl: 'https://example.com/v1',
                    model: 'test-model',
                  ),
                ),
              )
              .drain<void>();
          return AgentRunOutcome.completed;
        },
      )!;
      expect(await run2.done, AgentRunOutcome.completed);

      expect(ctx.serverMock.calledTools, ['delete_ticket']);
      final resultEvent = (await ctx.eventRepo.listEventsByTurn(ctx.turnId))
          .singleWhere((e) =>
              e.eventType == ChatEventType.toolResult &&
              e.payloadJson?['providerCallId'] == 'call_mcp_del_ok');
      expect(resultEvent.payloadJson?['toolName'], ctx.destructiveToolName);
      expect(
        (await ctx.turnRepo.getTurn(ctx.turnId))?.status,
        ChatTurnStatus.completed,
      );
    });

    test('call_tool cannot bypass ToolFailureGuard or WebLookupBudget', () {
      final turn = ChatTurn(
        id: 1,
        groupId: 1,
        status: ChatTurnStatus.running,
        userInput: 'check calendar and search',
      );
      final events = <ChatEvent>[
        for (var i = 0; i < 3; i++) ...[
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: i * 2 + 1,
            eventType: ChatEventType.turnStatus,
            role: MessageRole.system,
            content: 'planner_action_call_tool:call_tool',
          ),
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: i * 2 + 2,
            eventType: ChatEventType.toolError,
            role: MessageRole.system,
            content: 'failed',
            payloadJson: const {
              'toolName': 'list_calendar_events',
              'status': 'failure',
              'errorMessage': 'calendar_read_failed',
            },
          ),
        ],
      ];

      final failureGuard = ToolFailureGuard.from(turn, events);
      expect(failureGuard.pauses('list_calendar_events'), isTrue);

      final guardedDecision = failureGuard.enforce(
        const ModelTurnDecision(
          toolCalls: [
            ModelToolCall(
              providerCallId: 'call_bypass_fail',
              toolName: CallToolHandler.toolName,
              sequence: 0,
              arguments: {
                'name': 'list_calendar_events',
                'arguments': {},
              },
            ),
          ],
          assistantMessage: null,
          providerState: {},
          isTerminal: false,
        ),
      );
      expect(guardedDecision.toolCalls, isEmpty);
      expect(guardedDecision.skippedToolCalls, hasLength(1));
      expect(
        guardedDecision.skippedToolCalls.single.reason,
        ToolFailureGuard.skipReason,
      );

      const limits = AgentLoopLimits(maxWebLookupRounds: 1);
      final webEvents = <ChatEvent>[
        ChatEvent(
          turnId: 1,
          groupId: 1,
          sequence: 1,
          eventType: ChatEventType.toolExecutionStarted,
          role: MessageRole.system,
          content: 'running',
          payloadJson: {
            'toolName': 'web_search',
            'status': ToolInvocationStatus.running.name,
            'arguments': const {'query': 'news'},
          },
        ),
      ];
      final webBudget = WebLookupBudget.from(turn, webEvents, limits);
      expect(webBudget.remaining, 0);

      final budgetDecision = webBudget.enforce(
        const ModelTurnDecision(
          toolCalls: [
            ModelToolCall(
              providerCallId: 'call_bypass_web',
              toolName: CallToolHandler.toolName,
              sequence: 0,
              arguments: {
                'name': 'web_search',
                'arguments': {'query': 'more news'},
              },
            ),
          ],
          assistantMessage: null,
          providerState: {},
          isTerminal: false,
        ),
      );
      expect(budgetDecision.toolCalls, isEmpty);
      expect(budgetDecision.skippedToolCalls, hasLength(1));
      expect(
        budgetDecision.skippedToolCalls.single.reason,
        WebLookupBudget.skipReason,
      );
    });

    test('toolArgumentsForLog redacts private arguments wrapped in call_tool',
        () {
      final redacted = toolArgumentsForLog('call_tool', {
        'name': 'create_skill',
        'arguments': {'secretBody': 'sensitive-user-data'},
      });
      expect(redacted, isNot(contains('sensitive-user-data')));
      expect(redacted, contains('create_skill'));
      expect(redacted, contains('private creation arguments'));
    });
  });
}

class _StubMcpBackend {
  _StubMcpBackend({required this.tools});

  final List<Map<String, Object?>> tools;
  final calledTools = <String>[];

  late final http.Client client = MockClient.streaming((request, body) async {
    final payload =
        jsonDecode(await body.bytesToString()) as Map<String, dynamic>;
    final method = payload['method'] as String;
    if (method == 'notifications/initialized') {
      return http.StreamedResponse(const Stream.empty(), 202);
    }
    final id = payload['id'] as int;
    if (method == 'initialize') {
      return _json(
        {
          'jsonrpc': '2.0',
          'id': id,
          'result': {
            'protocolVersion': '2025-03-26',
            'capabilities': {'tools': <String, Object?>{}},
          },
        },
        headers: const {'mcp-session-id': 'stub-session'},
      );
    }
    if (method == 'tools/list') {
      return _json({
        'jsonrpc': '2.0',
        'id': id,
        'result': {'tools': tools},
      });
    }
    if (method == 'tools/call') {
      final params = Map<String, dynamic>.from(payload['params'] as Map);
      final name = params['name'] as String;
      calledTools.add(name);
      return _json({
        'jsonrpc': '2.0',
        'id': id,
        'result': {
          'content': [
            {'type': 'text', 'text': 'deleted'},
          ],
        },
      });
    }
    return _json({'jsonrpc': '2.0', 'id': id, 'result': <String, Object?>{}});
  });

  http.StreamedResponse _json(
    Map<String, Object?> body, {
    Map<String, String> headers = const {},
  }) =>
      http.StreamedResponse(
        Stream.value(utf8.encode(jsonEncode(body))),
        200,
        headers: {'content-type': 'application/json', ...headers},
      );
}
