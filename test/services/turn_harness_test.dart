import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/models/agent/agent_action.dart';
import 'package:ai_chat/models/agent/agent_loop_limits.dart';
import 'package:ai_chat/models/agent/model_tool_call.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/agent/planner_tool_option.dart';
import 'package:ai_chat/models/tool/tool_access_snapshot.dart';
import 'package:ai_chat/models/tool/tool_argument_property.dart';
import 'package:ai_chat/models/tool/tool_argument_schema.dart';
import 'package:ai_chat/models/agent/stop_verification_result.dart';
import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/artifact/artifact_record.dart';
import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat/send_message_request.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/interaction/ask_user_question_request.dart';
import 'package:ai_chat/models/interaction/ask_user_question_response.dart';
import 'package:ai_chat/models/llm/base_llm.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/session/context_compaction_config.dart';
import 'package:ai_chat/models/session/model_budget_profile.dart';
import 'package:ai_chat/models/session/session_context_snapshot.dart';
import 'package:ai_chat/models/session/session_runtime_config.dart';
import 'package:ai_chat/models/session/session_runtime_marker.dart';
import 'package:ai_chat/models/skill/invoked_skill_context.dart';
import 'package:ai_chat/models/tool/tool_call.dart';
import 'package:ai_chat/models/tool/tool_definition.dart';
import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/models/tool/tool_policy.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/repositories/chat_turn_step_repository.dart';
import 'package:ai_chat/repositories/session_context_snapshot_repository.dart';
import 'package:ai_chat/services/agent_planner_service.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/assistant_profile_store.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/decision_tool_call_executor.dart';
import 'package:ai_chat/services/follow_up_dispatch_queue.dart';
import 'package:ai_chat/services/model_budget_registry.dart';
import 'package:ai_chat/services/prompt/runtime_user_context_service.dart';
import 'package:ai_chat/services/session_context_projector.dart';
import 'package:ai_chat/services/session_context_service.dart';
import 'package:ai_chat/services/session_summary_service.dart';
import 'package:ai_chat/services/session_token_budget_service.dart';
import 'package:ai_chat/services/skills/explicit_skill_invocation_parser.dart';
import 'package:ai_chat/services/skills/skill_runtime_service.dart';
import 'package:ai_chat/services/skills/skill_storage_service.dart';
import 'package:ai_chat/services/tool_policy_service.dart';
import 'package:ai_chat/services/turn_harness.dart';
import 'package:ai_chat/services/turn_verifier.dart';
import 'package:ai_chat/services/tool_call_service.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/core/tool_argument_resolution.dart';
import 'package:ai_chat/tools/core/tool_handler.dart';
import 'package:ai_chat/tools/core/tool_runtime_registry.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/services/transcript_builder_service.dart';
import 'package:ai_chat/storage/chat_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ai_chat/tools/handlers/fetch_webpage_tool_handler.dart';
import 'package:ai_chat/tools/handlers/glob_tool_handler.dart';
import 'package:ai_chat/tools/handlers/grep_tool_handler.dart';
import 'package:ai_chat/tools/handlers/ls_tool_handler.dart';
import 'package:ai_chat/tools/handlers/read_tool_handler.dart';
import 'package:ai_chat/tools/handlers/search_chat_history_tool_handler.dart';
import 'package:ai_chat/tools/handlers/update_assistant_personality_tool_handler.dart';
import 'package:ai_chat/tools/handlers/web_search_tool_handler.dart';
import 'package:ai_chat/tools/handlers/write_tool_handler.dart';

void main() {
  group('TurnHarness', () {
    test('tool definition defaults to non-concurrency-safe', () {
      const definition = ToolDefinition(
        name: 'demo_tool',
        title: 'Demo Tool',
      );

      expect(definition.isConcurrencySafe, isFalse);
    });

    test('read-oriented tools are marked concurrency-safe', () {
      Future<ToolResult> fakeWebSearcher({
        required String query,
        int? maxResults,
        bool includeImages = false,
      }) async {
        return const ToolResult(
          toolName: 'web_search',
          status: ToolExecutionStatus.success,
          summary: 'ok',
        );
      }

      Future<ToolResult> fakeWebpageFetcher({
        required int groupId,
        required String url,
        required String prompt,
        LLMConfig? sideRuntimeConfigOverride,
      }) async {
        return const ToolResult(
          toolName: 'fetch_webpage',
          status: ToolExecutionStatus.success,
          summary: 'ok',
        );
      }

      Future<ToolResult> fakeChatHistorySearcher({
        required int groupId,
        required List<String> queries,
        required int maxResults,
        int? beforeMessageId,
      }) async {
        return const ToolResult(
          toolName: 'search_chat_history',
          status: ToolExecutionStatus.success,
          summary: 'ok',
        );
      }

      expect(ReadToolHandler().definition.isConcurrencySafe, isTrue);
      expect(LsToolHandler().definition.isConcurrencySafe, isTrue);
      expect(GrepToolHandler().definition.isConcurrencySafe, isTrue);
      expect(GlobToolHandler().definition.isConcurrencySafe, isTrue);
      expect(
        WebSearchToolHandler(webSearcher: fakeWebSearcher)
            .definition
            .isConcurrencySafe,
        isTrue,
      );
      expect(
        FetchWebpageToolHandler(webpageFetcher: fakeWebpageFetcher)
            .definition
            .isConcurrencySafe,
        isTrue,
      );
      expect(
        SearchChatHistoryToolHandler(searcher: fakeChatHistorySearcher)
            .definition
            .isConcurrencySafe,
        isTrue,
      );
      expect(WriteToolHandler().definition.isConcurrencySafe, isFalse);
    });

    test('direct terminal planner answer does not stream an extra final answer',
        () async {
      final eventRepository = _InMemoryChatEventRepository();
      final turnRepository = _InMemoryChatTurnRepository();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 1,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '你是谁？',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;
      final harness = TurnHarness(
        plannerService: _NativeDecisionPlannerService([
          const ModelTurnDecision(
            toolCalls: [],
            assistantMessage: '我是你的 AI 助手。',
            diagnosticCode: 'planner_action_respond',
            providerState: {'response_id': 'resp_direct_1'},
            providerStyle: ChatTurnProviderStyle.openaiResponses,
            modelName: 'gpt-5.4',
            isTerminal: true,
          ),
        ]),
        turnRepository: turnRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: _AlwaysStopVerifier(),
        toolCallService: _FakeToolCallService(
          executeResult: const ToolPreparationResult.noTool(),
        ),
        limits: const AgentLoopLimits(maxIterations: 4),
        chatStorage: _NoopChatStorage(),
      );

      final emitted = await harness
          .runTurn(
            turn: turn,
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      expect(
        emitted.map((event) => event.eventType),
        containsAllInOrder([
          ChatEventType.userMessage,
          ChatEventType.turnStatus,
          ChatEventType.finalAnswer,
        ]),
      );
      final finalAnswer = emitted.firstWhere(
        (event) => event.eventType == ChatEventType.finalAnswer,
      );
      expect(finalAnswer.content, '我是你的 AI 助手。');
    });

    test('explicit skills enter the transcript once before their accepted inputs',
        () async {
      final root = await Directory.systemTemp.createTemp('turn-skill-fixture-');
      addTearDown(() => root.delete(recursive: true));
      final storage = SkillStorageService(rootDirectoryProvider: () async => root);
      final parser = ExplicitSkillInvocationParser(
        skillRuntimeService: SkillRuntimeService(storageService: storage),
      );
      for (final id in ['review', 'compare']) {
        final directory = await storage.skillDirectory(id);
        await directory.create();
        await File('${directory.path}/SKILL.md').writeAsString(
          '---\nname: $id\ndescription: Workflow $id\n---\nInstructions for $id.',
        );
      }
      final parsed = await parser.parse('/review Check the proposed changes');
      final seededSkill = parsed.invokedSkill!;
      final followUps = FollowUpDispatchQueue();
      followUps.enqueue(
        groupId: 1,
        request: const SendMessageRequest(
          text: '/review Look for gaps',
          additionalStartMessages: [SendMessageRequest(
            text: '/compare\nCompare with the baseline\nCall out tradeoffs.',
          )],
        ),
      );
      final eventRepository = _InMemoryChatEventRepository();
      final turnRepository = _InMemoryChatTurnRepository();
      final id = await turnRepository.createTurn(ChatTurn(
        id: 1,
        groupId: 1,
        status: ChatTurnStatus.running,
        userInput: parsed.cleanedUserText,
        providerStateJson: {
          'runtime_context': {
            'seeded_user_messages': [{
              'text': parsed.cleanedUserText,
              'kind': 'start',
              'messageId': 6,
              InvokedSkillContext.explicitEventKey: seededSkill.toJson(),
            }],
          },
        },
      ));
      final planner = _RecordingDecisionPlannerService([
        const ModelTurnDecision(
          toolCalls: [],
          assistantMessage: 'The review is complete.',
          diagnosticCode: 'planner_action_respond',
          providerState: {'response_id': 'resp_review'},
          isTerminal: true,
        ),
      ]);
      final harness = TurnHarness(
        plannerService: planner,
        turnRepository: turnRepository,
        eventRepository: eventRepository,
        transcriptBuilderService:
            TranscriptBuilderService(eventRepository: eventRepository),
        turnVerifier: _AlwaysStopVerifier(),
        toolCallService: _FakeToolCallService(
          executeResult: const ToolPreparationResult.noTool(),
        ),
        chatStorage: _NoopChatStorage(),
        followUpDispatchQueue: followUps,
        explicitSkillParser: parser,
      );
      await harness.runTurn(
        turn: (await turnRepository.getTurn(id))!,
        config: ChatConfig(systemPrompt: ''),
      ).drain<void>();

      final inputs = eventRepository.events.where(
        (event) => event.eventType == ChatEventType.userMessage,
      ).toList();
      expect(inputs.map((event) => event.content), [
        contains('Instructions for review.'),
        'Check the proposed changes',
        'Look for gaps',
        contains('Instructions for compare.'),
        'Compare with the baseline\nCall out tradeoffs.',
      ]);
      expect(inputs.first.payloadJson?['sourceMessageId'], 6);
      expect(inputs.first.payloadJson?[InvokedSkillContext.explicitEventKey],
          containsPair('skillId', 'review'));
      expect(inputs[3].payloadJson?[InvokedSkillContext.explicitEventKey],
          containsPair('skillId', 'compare'));
      expect(inputs[1].payloadJson?['skillReadReceipt'], {
        'skillId': 'review',
        'name': 'review',
        'qualifiedPath': '/skills/installed/review',
      });
      expect(inputs[2].payloadJson?['skillReadReceipt'], isNull);
      expect(inputs[4].payloadJson?['skillReadReceipt'], {
        'skillId': 'compare',
        'name': 'compare',
        'qualifiedPath': '/skills/installed/compare',
      });
      expect(planner.capturedPlannerMessages.single?.map((message) => message.text),
          containsAllInOrder(inputs.map((event) => event.content)));
    });

    test('planner boundary drains steer follow-up as additional start input',
        () async {
      final eventRepository = _InMemoryChatEventRepository();
      final turnRepository = _InMemoryChatTurnRepository();
      final followUpQueue = FollowUpDispatchQueue();
      final planner = _RecordingDecisionPlannerService([
        const ModelTurnDecision(
          toolCalls: [],
          assistantMessage: '收到补充输入。',
          diagnosticCode: 'planner_action_respond',
          providerState: {'response_id': 'resp_follow_up_start'},
          providerStyle: ChatTurnProviderStyle.openaiResponses,
          modelName: 'gpt-5.4',
          isTerminal: true,
        ),
      ]);
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 1,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '第一问',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;
      followUpQueue.enqueue(
        groupId: 1,
        request: const SendMessageRequest(
          text: '补充一条',
          dispatchMode: SendMessageDispatchMode.steer,
        ),
      );
      final harness = TurnHarness(
        plannerService: planner,
        turnRepository: turnRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: _AlwaysStopVerifier(),
        toolCallService: _FakeToolCallService(
          executeResult: const ToolPreparationResult.noTool(),
        ),
        chatStorage: _NoopChatStorage(),
        followUpDispatchQueue: followUpQueue,
      );

      final emitted = await harness
          .runTurn(
            turn: turn,
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      final userEvents = emitted
          .where((event) => event.eventType == ChatEventType.userMessage)
          .toList(growable: false);
      expect(userEvents.map((event) => event.content), ['第一问', '补充一条']);
      expect(
        userEvents.map((event) => event.userMessageKind?.name),
        ['start', 'start'],
      );
      expect(userEvents.first.payloadJson?['dispatchMode'], isNull);
      expect(userEvents.last.payloadJson?['dispatchMode'], 'steer');
      expect(
        planner.capturedPlannerMessages.single
            ?.where((message) => message.role == MessageRole.user)
            .map((message) => message.text)
            .toList(),
        ['第一问', '补充一条'],
      );
    });

    test('steer follow-up becomes follow_up after a non-user event exists',
        () async {
      final eventRepository = _InMemoryChatEventRepository();
      final turnRepository = _InMemoryChatTurnRepository();
      final followUpQueue = FollowUpDispatchQueue();
      final planner = _QueueingDecisionPlannerService(
        queue: followUpQueue,
        queueAfterCall: 1,
        queuedRequest: const SendMessageRequest(
          text: '请顺着刚才的中断继续',
          dispatchMode: SendMessageDispatchMode.steer,
        ),
        decisions: [
          const ModelTurnDecision(
            toolCalls: [
              ModelToolCall(
                toolName: 'web_search',
                arguments: {'query': 'OpenAI latest'},
                sequence: 0,
              ),
            ],
            assistantMessage: null,
            diagnosticCode: 'planner_tool_round',
            providerState: {'response_id': 'resp_tool_round'},
            providerStyle: ChatTurnProviderStyle.openaiResponses,
            modelName: 'gpt-5.4',
            isTerminal: false,
          ),
          const ModelTurnDecision(
            toolCalls: [],
            assistantMessage: '继续完成上一轮。',
            diagnosticCode: 'planner_action_respond',
            providerState: {'response_id': 'resp_after_follow_up'},
            providerStyle: ChatTurnProviderStyle.openaiResponses,
            modelName: 'gpt-5.4',
            isTerminal: true,
          ),
        ],
      );
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 1,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '第一问',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;
      final harness = TurnHarness(
        plannerService: planner,
        turnRepository: turnRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: _AlwaysStopVerifier(),
        toolCallService: _FakeToolCallService(
          executeResult: const ToolPreparationResult.noTool(),
        ),
        decisionToolCallExecutor: _FakeDecisionToolCallExecutor(),
        chatStorage: _NoopChatStorage(),
        followUpDispatchQueue: followUpQueue,
      );

      final emitted = await harness
          .runTurn(
            turn: turn,
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      final userEvents = emitted
          .where((event) => event.eventType == ChatEventType.userMessage)
          .toList(growable: false);
      expect(userEvents.map((event) => event.content), [
        '第一问',
        '请顺着刚才的中断继续',
      ]);
      expect(
        userEvents.map((event) => event.userMessageKind?.name),
        ['start', 'followUp'],
      );
      expect(userEvents.first.payloadJson?['dispatchMode'], isNull);
      expect(userEvents.last.payloadJson?['dispatchMode'], 'steer');
      expect(planner.planCalls, 2);
      expect(
        planner.capturedPlannerMessages.last
            ?.where((message) => message.role == MessageRole.user)
            .map((message) => message.text)
            .toList(),
        ['第一问', '请顺着刚才的中断继续'],
      );
    });

    test('emits scoped reasoning for tool-use and final-answer decisions',
        () async {
      final eventRepository = _InMemoryChatEventRepository();
      final turnRepository = _InMemoryChatTurnRepository();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 1,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '查一下资料再总结',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;

      final harness = TurnHarness(
        plannerService: _NativeDecisionPlannerService([
          const ModelTurnDecision(
            toolCalls: [
              ModelToolCall(
                toolName: 'web_search',
                arguments: {'query': 'OpenAI latest'},
                sequence: 0,
              ),
            ],
            assistantMessage: null,
            visibleReasoning: '需要先联网确认最新信息。',
            providerState: {'response_id': 'resp_tool'},
            providerStyle: ChatTurnProviderStyle.openaiResponses,
            modelName: 'gpt-5.4',
            isTerminal: false,
          ),
          const ModelTurnDecision(
            toolCalls: [],
            assistantMessage: '这是最终总结。',
            visibleReasoning: '已经拿到资料，可以整理答案。',
            providerState: {'response_id': 'resp_final'},
            providerStyle: ChatTurnProviderStyle.openaiResponses,
            modelName: 'gpt-5.4',
            isTerminal: true,
          ),
        ]),
        turnRepository: turnRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: _AlwaysStopVerifier(),
        toolCallService: _FakeToolCallService(
          executeResult: const ToolPreparationResult.noTool(),
        ),
        decisionToolCallExecutor: _FakeDecisionToolCallExecutor(),
        limits: const AgentLoopLimits(maxIterations: 4),
        chatStorage: _NoopChatStorage(),
      );

      final emitted = await harness
          .runTurn(
            turn: turn,
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      final reasoningEvents = emitted
          .where((event) =>
              event.eventType == ChatEventType.assistantReasoningDelta)
          .toList();
      expect(reasoningEvents, hasLength(2));
      expect(reasoningEvents.first.content, '需要先联网确认最新信息。');
      expect(
          reasoningEvents.first.payloadJson, containsPair('scope', 'tool_use'));
      expect(reasoningEvents.last.content, '已经拿到资料，可以整理答案。');
      expect(
        reasoningEvents.last.payloadJson,
        containsPair('scope', 'final_answer'),
      );
      expect(
        emitted.map((event) => event.eventType),
        containsAllInOrder([
          ChatEventType.userMessage,
          ChatEventType.assistantReasoningDelta,
          ChatEventType.turnStatus,
          ChatEventType.assistantReasoningDelta,
          ChatEventType.turnStatus,
          ChatEventType.finalAnswer,
        ]),
      );
    });

    test(
        'runs tool call, records tool result, then completes with terminal answer',
        () async {
      final eventRepository = _InMemoryChatEventRepository();
      final turnRepository = _InMemoryChatTurnRepository();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 1,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '帮我查数据库版本',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;

      final harness = TurnHarness(
        plannerService: _FakePlannerService([
          const AgentAction.callTool(
            ToolCall(
              toolName: 'search_chat_history',
              arguments: {'query': '数据库'},
            ),
            diagnosticCode: 'planner_action_call_tool',
          ),
          const AgentAction.respond(
            '根据工具结果生成最终回答',
            diagnosticCode: 'planner_action_respond',
          ),
        ]),
        turnRepository: turnRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: _AlwaysStopVerifier(),
        toolCallService: _FakeToolCallService(
          executeResult: const ToolPreparationResult(
            toolInvocation: ToolInvocation(
              toolName: 'search_chat_history',
              arguments: {'query': '数据库'},
              status: ToolInvocationStatus.running,
              summary: '正在执行工具：搜索历史',
              requiresConfirmation: false,
            ),
            toolAccess: ToolAccessSnapshot(
              definition: ToolDefinition(
                name: 'search_chat_history',
                title: '搜索聊天记录',
              ),
              executionDecision: ToolPolicyDecision.autoRun,
              executionPolicyLabel: 'auto_run',
              isVisibleToPlanner: true,
            ),
            toolResult: ToolResult(
              toolName: 'search_chat_history',
              status: ToolExecutionStatus.success,
              summary: '已找到数据库版本是 7',
              executionPolicy: 'auto_run',
              toolAccess: {
                'toolName': 'search_chat_history',
                'executionDecision': 'autoRun',
                'executionPolicy': 'auto_run',
                'isVisibleToPlanner': true,
              },
            ),
          ),
        ),
        limits: const AgentLoopLimits(maxIterations: 4),
        chatStorage: _NoopChatStorage(),
      );

      final emitted = await harness
          .runTurn(
            turn: turn,
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      expect(
        emitted.map((event) => event.eventType),
        containsAllInOrder([
          ChatEventType.userMessage,
          ChatEventType.turnStatus,
          ChatEventType.assistantToolCall,
          ChatEventType.toolExecutionStarted,
          ChatEventType.toolResult,
          ChatEventType.turnStatus,
          ChatEventType.finalAnswer,
        ]),
      );
      final finalAnswerEvent = emitted.firstWhere(
        (event) => event.eventType == ChatEventType.finalAnswer,
      );
      expect(finalAnswerEvent.content, '根据工具结果生成最终回答');
      expect((await turnRepository.getTurn(turnId))!.status,
          ChatTurnStatus.completed);
      final turnStatusContents = emitted
          .where((event) => event.eventType == ChatEventType.turnStatus)
          .map((event) => event.content)
          .toList();
      expect(
        turnStatusContents,
        containsAll([
          'planner_action_call_tool:search_chat_history',
          'planner_action_respond',
        ]),
      );
      final toolCallEvent = emitted.firstWhere(
        (event) => event.eventType == ChatEventType.assistantToolCall,
      );
      expect(toolCallEvent.content, '准备执行工具：搜索聊天记录');
      expect(toolCallEvent.payloadJson?['toolName'], 'search_chat_history');
      expect(toolCallEvent.payloadJson?['status'], 'proposed');
      expect(toolCallEvent.payloadJson?['summary'], '准备执行工具：搜索聊天记录');
      final executionStartedEvent = emitted.firstWhere(
        (event) => event.eventType == ChatEventType.toolExecutionStarted,
      );
      expect(executionStartedEvent.content, '正在执行工具：搜索历史');
      expect(executionStartedEvent.payloadJson?['toolName'],
          'search_chat_history');
      expect(executionStartedEvent.payloadJson?['status'], 'running');
      expect(executionStartedEvent.payloadJson?['executionPolicy'], isNull);
      expect(
        executionStartedEvent.payloadJson?['toolAccess']?['executionPolicy'],
        'auto_run',
      );
      final toolResultEvent = emitted.firstWhere(
        (event) => event.eventType == ChatEventType.toolResult,
      );
      expect(toolResultEvent.content, '已找到数据库版本是 7');
      expect(toolResultEvent.content, isNot(contains('命中历史消息')));
      expect(toolResultEvent.payloadJson?['executionPolicy'], isNull);
      expect(
        toolResultEvent.payloadJson?['toolAccess']?['executionPolicy'],
        'auto_run',
      );
    });

    test('turn harness delegates tool decisions to decision executor',
        () async {
      final eventRepository = _InMemoryChatEventRepository();
      final turnRepository = _InMemoryChatTurnRepository();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 11,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '帮我读取文件',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;
      final fakeExecutor = _FakeDecisionToolCallExecutor(
        updates: [
          DecisionToolExecutionUpdate.event(
            ChatEvent(
              turnId: turnId,
              groupId: 1,
              sequence: 3,
              eventType: ChatEventType.toolResult,
              role: MessageRole.system,
              content: '已执行工具批次',
            ),
          ),
          const DecisionToolExecutionUpdate.summary(
            DecisionToolExecutionSummary(
              executedToolCount: 1,
              enteredAwaitingConfirmation: true,
              shouldStopFurtherExecution: true,
            ),
          ),
        ],
      );

      final harness = TurnHarness(
        plannerService: _NativeDecisionPlannerService([
          const ModelTurnDecision(
            toolCalls: [
              ModelToolCall(
                toolName: 'Read',
                arguments: {'file_path': 'foo.txt'},
                sequence: 1,
              ),
            ],
            assistantMessage: null,
            diagnosticCode: 'planner_action_call_tool',
            providerState: {},
            isTerminal: false,
          ),
        ]),
        turnRepository: turnRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: _AlwaysStopVerifier(),
        toolCallService: _FakeToolCallService(
          executeResult: const ToolPreparationResult.noTool(),
        ),
        decisionToolCallExecutor: fakeExecutor,
        chatStorage: _NoopChatStorage(),
      );

      final emitted = await harness
          .runTurn(
            turn: turn,
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      expect(fakeExecutor.executeCalls, hasLength(1));
      expect(
        emitted.map((event) => event.eventType),
        contains(ChatEventType.toolResult),
      );
    });

    test('groups consecutive concurrency-safe tools into batches', () {
      final executor = DefaultDecisionToolCallExecutor(
        turnRepository: _InMemoryChatTurnRepository(),
        eventRepository: _InMemoryChatEventRepository(),
        toolCallService: _FakeToolCallService(
          executeResult: const ToolPreparationResult.noTool(),
          definitionsByName: const {
            'Read': ToolDefinition(
              name: 'Read',
              title: 'Read',
              isConcurrencySafe: true,
            ),
            'Grep': ToolDefinition(
              name: 'Grep',
              title: 'Grep',
              isConcurrencySafe: true,
            ),
            'Write': ToolDefinition(
              name: 'Write',
              title: 'Write',
              isConcurrencySafe: false,
            ),
            'Glob': ToolDefinition(
              name: 'Glob',
              title: 'Glob',
              isConcurrencySafe: true,
            ),
          },
        ),
        limits: const AgentLoopLimits(),
      );

      final batches = executor.debugBuildExecutionBatches([
        const ModelToolCall(
          toolName: 'Read',
          arguments: {'file_path': 'a.txt'},
          sequence: 1,
        ),
        const ModelToolCall(
          toolName: 'Grep',
          arguments: {'pattern': 'foo'},
          sequence: 2,
        ),
        const ModelToolCall(
          toolName: 'Write',
          arguments: {'file_path': 'b.txt', 'content': 'x'},
          sequence: 3,
        ),
        const ModelToolCall(
          toolName: 'Read',
          arguments: {'file_path': 'c.txt'},
          sequence: 4,
        ),
        const ModelToolCall(
          toolName: 'Glob',
          arguments: {'pattern': '*.md'},
          sequence: 5,
        ),
      ]);

      expect(
        batches
            .map((batch) =>
                batch.toolCalls.map((call) => call.toolName).toList())
            .toList(),
        [
          ['Read', 'Grep'],
          ['Write'],
          ['Read', 'Glob'],
        ],
      );
      expect(
        batches.map((batch) => batch.isConcurrent).toList(),
        [true, false, true],
      );
    });

    test('pauses turn when tool requires confirmation', () async {
      final eventRepository = _InMemoryChatEventRepository();
      final turnRepository = _InMemoryChatTurnRepository();
      final turn = ChatTurn(
        id: 2,
        groupId: 1,
        status: ChatTurnStatus.running,
        userInput: '提醒我明晚交周报',
      );
      await turnRepository.createTurn(turn);

      final harness = TurnHarness(
        plannerService: _FakePlannerService([
          const AgentAction.callTool(
            ToolCall(
              toolName: 'create_reminder',
              arguments: {'title': '交周报'},
            ),
          ),
        ]),
        turnRepository: turnRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: _AlwaysStopVerifier(),
        toolCallService: _FakeToolCallService(
          executeResult: const ToolPreparationResult(
            toolInvocation: ToolInvocation(
              toolName: 'create_reminder',
              arguments: {'title': '交周报'},
              status: ToolInvocationStatus.awaitingConfirmation,
              summary: '准备执行工具：创建提醒',
              requiresConfirmation: true,
            ),
            toolAccess: ToolAccessSnapshot(
              definition: ToolDefinition(
                name: 'create_reminder',
                title: '创建提醒',
              ),
              executionDecision: ToolPolicyDecision.requireConfirmation,
              executionPolicyLabel: 'require_confirmation',
              isVisibleToPlanner: true,
            ),
            toolResult: null,
          ),
        ),
        limits: const AgentLoopLimits(maxIterations: 4),
        chatStorage: _NoopChatStorage(),
      );

      final emitted = await harness
          .runTurn(
            turn: turn,
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      expect(emitted.map((event) => event.eventType),
          contains(ChatEventType.assistantToolConfirmation));
      final confirmationEvent = emitted.firstWhere(
        (event) => event.eventType == ChatEventType.assistantToolConfirmation,
      );
      expect(confirmationEvent.payloadJson?['executionPolicy'], isNull);
      expect(
        confirmationEvent.payloadJson?['toolAccess']?['executionPolicy'],
        'require_confirmation',
      );
      expect((await turnRepository.getTurn(2))!.status,
          ChatTurnStatus.awaitingToolConfirmation);
    });

    test('fails turn when tool execution keeps failing beyond limit', () async {
      final eventRepository = _InMemoryChatEventRepository();
      final turnRepository = _InMemoryChatTurnRepository();
      final turn = ChatTurn(
        id: 3,
        groupId: 1,
        status: ChatTurnStatus.running,
        userInput: '连续调用失败',
      );
      await turnRepository.createTurn(turn);

      final harness = TurnHarness(
        plannerService: _FakePlannerService([
          const AgentAction.callTool(
            ToolCall(
              toolName: 'search_chat_history',
              arguments: {'query': '数据库'},
            ),
          ),
          const AgentAction.callTool(
            ToolCall(
              toolName: 'search_chat_history',
              arguments: {'query': '数据库'},
            ),
          ),
        ]),
        turnRepository: turnRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: _AlwaysStopVerifier(),
        toolCallService: _FakeToolCallService(
          executeResult: const ToolPreparationResult(
            toolInvocation: ToolInvocation(
              toolName: 'search_chat_history',
              arguments: {'query': '数据库'},
              status: ToolInvocationStatus.running,
              summary: '正在执行工具：搜索历史',
              requiresConfirmation: false,
            ),
            toolResult: ToolResult(
              toolName: 'search_chat_history',
              status: ToolExecutionStatus.failure,
              summary: '搜索失败',
              errorMessage: 'search_failed',
            ),
          ),
        ),
        limits:
            const AgentLoopLimits(maxIterations: 4, maxConsecutiveFailures: 1),
        chatStorage: _NoopChatStorage(),
      );

      final emitted = await harness
          .runTurn(
            turn: turn,
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      expect(emitted.map((event) => event.eventType),
          contains(ChatEventType.toolError));
      expect((await turnRepository.getTurn(3))!.status, ChatTurnStatus.failed);
    });

    test('resume after confirmation does not append duplicate started event',
        () async {
      final eventRepository = _InMemoryChatEventRepository();
      final turnRepository = _InMemoryChatTurnRepository();
      final turn = ChatTurn(
        id: 33,
        groupId: 1,
        status: ChatTurnStatus.awaitingToolConfirmation,
        userInput: '确认后执行',
      );
      await turnRepository.createTurn(turn);

      final harness = TurnHarness(
        plannerService: _NativeDecisionPlannerService([
          const ModelTurnDecision(
            toolCalls: [],
            assistantMessage: '提醒已经创建',
            providerState: {'response_id': 'resp_after_confirm'},
            isTerminal: true,
          ),
        ]),
        turnRepository: turnRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: _AlwaysStopVerifier(),
        toolCallService: _FakeToolCallService(
          executeResult: const ToolPreparationResult(
            toolInvocation: ToolInvocation(
              toolName: 'create_reminder',
              arguments: {'title': '交周报'},
              status: ToolInvocationStatus.running,
              summary: '正在执行工具：创建提醒',
              requiresConfirmation: false,
            ),
            toolResult: ToolResult(
              toolName: 'create_reminder',
              status: ToolExecutionStatus.success,
              summary: '已创建提醒',
            ),
            executionStarted: true,
          ),
        ),
        limits: const AgentLoopLimits(maxIterations: 4),
        chatStorage: _NoopChatStorage(),
      );

      final emitted = await harness
          .resumeAfterConfirmation(
            turnId: 33,
            invocation: const ToolInvocation(
              toolName: 'create_reminder',
              arguments: {'title': '交周报'},
              status: ToolInvocationStatus.awaitingConfirmation,
              summary: '请确认执行工具：创建提醒',
              requiresConfirmation: true,
            ),
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      expect(
        emitted.where(
            (event) => event.eventType == ChatEventType.assistantToolCall),
        isEmpty,
      );
      expect(
        emitted.where((event) => event.eventType == ChatEventType.toolResult),
        hasLength(1),
      );
    });

    for (final optedIn in [true, false]) {
      test('only verified opted-in output can finish without a text round ($optedIn)', () async {
        final events = _InMemoryChatEventRepository();
        final turns = _InMemoryChatTurnRepository();
        final id = await turns.createTurn(ChatTurn(
          id: 301,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '做一张互动图',
          providerStyle: ChatTurnProviderStyle.openaiResponses,
          modelName: 'test',
        ));
        final planner = _NativeDecisionPlannerService([
          ModelTurnDecision(
            assistantMessage: null,
            toolCalls: [ModelToolCall(
              providerCallId: 'visual',
              toolName: 'create_visualization',
              arguments: {'id': 'chart', if (optedIn) 'final_delivery': true},
              sequence: 1,
            )],
            providerState: const {},
            isTerminal: false,
          ),
          const ModelTurnDecision(
            toolCalls: [],
            assistantMessage: '补充说明',
            providerState: {},
            isTerminal: true,
          ),
        ]);
        final harness = TurnHarness(
          plannerService: planner,
          turnRepository: turns,
          turnStepRepository: _InMemoryChatTurnStepRepository(),
          eventRepository: events,
          transcriptBuilderService: TranscriptBuilderService(eventRepository: events),
          turnVerifier: _AlwaysStopVerifier(),
          toolCallService: _FakeToolCallService(
            executeResult: const ToolPreparationResult(
              toolInvocation: ToolInvocation(
                toolName: 'create_visualization',
                arguments: {'id': 'chart'},
                status: ToolInvocationStatus.running,
                summary: '绘制图表',
                requiresConfirmation: false,
              ),
              toolResult: ToolResult(
                toolName: 'create_visualization',
                status: ToolExecutionStatus.success,
                data: {'artifactId': 'chart', 'sourcePath': '/workspaces/w/chart.html', 'bytes': 900},
              ),
            ),
          ),
          limits: const AgentLoopLimits(),
          chatStorage: _NoopChatStorage(),
        );
        final emitted = await harness.runTurn(
          turn: (await turns.getTurn(id))!,
          config: ChatConfig(systemPrompt: ''),
        ).toList();
        expect(planner.nativeDecisionCalls, optedIn ? 1 : 2);
        final answer = emitted.singleWhere((e) => e.eventType == ChatEventType.finalAnswer);
        expect(answer.content, optedIn ? '' : '补充说明');
        expect(answer.payloadJson?['deliveryOnly'] == true, optedIn);
        expect((await turns.getTurn(id))?.status, ChatTurnStatus.completed);
      });
    }

    test('a saved application is followed by the requested chat answer',
        () async {
      final events = _InMemoryChatEventRepository();
      final turns = _InMemoryChatTurnRepository();
      final id = await turns.createTurn(ChatTurn(
        id: 301,
        groupId: 1,
        status: ChatTurnStatus.running,
        userInput: '先解释分摊方法，再给我一个可保存的小工具。',
        providerStyle: ChatTurnProviderStyle.openaiResponses,
        modelName: 'test',
      ));
      final planner = _NativeDecisionPlannerService([
        const ModelTurnDecision(
          toolCalls: [
            ModelToolCall(
              providerCallId: 'app',
              toolName: 'create_application',
              arguments: {'id': 'splitter', 'final_delivery': true},
              sequence: 1,
            ),
          ],
          assistantMessage: null,
          providerState: {},
          isTerminal: false,
        ),
        const ModelTurnDecision(
          toolCalls: [],
          assistantMessage: '把账单乘以每人的天数占比。可从应用卡打开分摊工具。',
          providerState: {},
          isTerminal: true,
        ),
      ]);
      final harness = TurnHarness(
        plannerService: planner,
        turnRepository: turns,
        turnStepRepository: _InMemoryChatTurnStepRepository(),
        eventRepository: events,
        transcriptBuilderService:
            TranscriptBuilderService(eventRepository: events),
        turnVerifier: TurnVerifier(),
        toolCallService: _FakeToolCallService(
          executeResult: const ToolPreparationResult(
            toolInvocation: ToolInvocation(
              toolName: 'create_application',
              arguments: {'id': 'splitter'},
              status: ToolInvocationStatus.running,
              summary: '保存分摊工具',
              requiresConfirmation: false,
            ),
            toolResult: ToolResult(
              toolName: 'create_application',
              status: ToolExecutionStatus.success,
              data: {
                'artifactId': 'splitter',
                'title': '分摊工具',
                'type': 'html',
                'instanceId': '0123456789abcdef0123456789abcdef',
                'sourcePath': '/workspaces/w/artifacts/splitter.html',
                'bytes': 900,
                'uses': <String>[],
              },
            ),
          ),
        ),
        limits: const AgentLoopLimits(),
        chatStorage: _NoopChatStorage(),
      );
      final emitted = await harness
          .runTurn(
            turn: (await turns.getTurn(id))!,
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();
      expect(planner.nativeDecisionCalls, 2);
      final saved = emitted.singleWhere(
          (event) => event.eventType == ChatEventType.toolResult);
      final answer = emitted.singleWhere(
          (event) => event.eventType == ChatEventType.finalAnswer);
      expect(saved.payloadJson?['providerCallId'], 'app');
      expect(saved.sequence, lessThan(answer.sequence));
      expect(answer.content, '把账单乘以每人的天数占比。可从应用卡打开分摊工具。');
      expect(answer.isDeliveryOnlyAnswer, isFalse);
      expect((await turns.getTurn(id))?.status, ChatTurnStatus.completed);
    });

    test(
        'continues loop after file tool failure and returns failure result to planner',
        () async {
      final eventRepository = _InMemoryChatEventRepository();
      final turnRepository = _InMemoryChatTurnRepository();
      final stepRepository = _InMemoryChatTurnStepRepository();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 301,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '读取不存在的文件后告诉我怎么处理',
          providerStyle: ChatTurnProviderStyle.openaiResponses,
          modelName: 'gpt-5.4',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;
      final plannerService = _NativeDecisionPlannerService([
        const ModelTurnDecision(
          toolCalls: [
            ModelToolCall(
              providerCallId: 'call_read_1',
              toolName: 'Read',
              arguments: {'file_path': 'missing.md'},
              sequence: 1,
            ),
          ],
          assistantMessage: null,
          providerState: {'response_id': 'resp_1'},
          isTerminal: false,
        ),
        const ModelTurnDecision(
          toolCalls: [],
          assistantMessage: '文件不存在，请先确认正确路径后我再继续。',
          diagnosticCode: 'planner_action_respond',
          providerState: {'response_id': 'resp_2'},
          isTerminal: true,
        ),
      ]);

      final harness = TurnHarness(
        plannerService: plannerService,
        turnRepository: turnRepository,
        turnStepRepository: stepRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: _AlwaysStopVerifier(),
        toolCallService: _FakeToolCallService(
          executeResult: const ToolPreparationResult(
            toolInvocation: ToolInvocation(
              toolName: 'Read',
              arguments: {'file_path': 'missing.md'},
              status: ToolInvocationStatus.running,
              summary: '正在执行工具：读取文件',
              requiresConfirmation: false,
            ),
            toolResult: ToolResult(
              toolName: 'Read',
              status: ToolExecutionStatus.failure,
              summary: 'Read failed: file not found',
              data: {
                'filePath': 'agent/missing.md',
                'message':
                    'Read failed: file not found\n实际文件路径：agent/missing.md',
              },
              errorMessage: 'file_not_found',
            ),
          ),
        ),
        limits:
            const AgentLoopLimits(maxIterations: 4, maxConsecutiveFailures: 2),
        chatStorage: _NoopChatStorage(),
      );

      final emitted = await harness
          .runTurn(
            turn: turn,
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      expect(plannerService.nativeDecisionCalls, 2);
      expect(
        emitted.map((event) => event.eventType),
        containsAllInOrder([
          ChatEventType.userMessage,
          ChatEventType.turnStatus,
          ChatEventType.assistantToolCall,
          ChatEventType.toolExecutionStarted,
          ChatEventType.toolError,
          ChatEventType.turnStatus,
          ChatEventType.finalAnswer,
        ]),
      );
      final toolErrorEvent = emitted.firstWhere(
        (event) => event.eventType == ChatEventType.toolError,
      );
      expect(toolErrorEvent.content, 'Read failed: file not found');
      expect(toolErrorEvent.status, 'file_not_found');
      expect(
        toolErrorEvent.payloadJson?['data'],
        containsPair('filePath', 'agent/missing.md'),
      );
      final step = (await stepRepository.listSteps(turnId)).single;
      expect(step.status, ChatTurnStepStatus.failed);
      expect(step.errorCode, 'file_not_found');
      final finalAnswerEvent = emitted.firstWhere(
        (event) => event.eventType == ChatEventType.finalAnswer,
      );
      expect(finalAnswerEvent.content, '文件不存在，请先确认正确路径后我再继续。');
      expect((await turnRepository.getTurn(turnId))!.status,
          ChatTurnStatus.completed);
    });

    test(
        'fallback planner carriers drop assistant-projected context instead of '
        'downgrading it to user carriers', () async {
      final eventRepository = _InMemoryChatEventRepository();
      final turnRepository = _InMemoryChatTurnRepository();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 44,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '继续',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;
      final harness = TurnHarness(
        plannerService: _NativeDecisionPlannerService(const []),
        turnRepository: turnRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: _AlwaysStopVerifier(),
        toolCallService: _FakeToolCallService(
          executeResult: const ToolPreparationResult.noTool(),
        ),
        limits: const AgentLoopLimits(maxIterations: 1),
        chatStorage: _NoopChatStorage(),
      );

      final carriers = harness.debugFallbackPlannerCarriersForTest([
        ChatEvent(
          turnId: turn.id!,
          groupId: turn.groupId,
          sequence: 1,
          eventType: ChatEventType.userMessage,
          role: MessageRole.user,
          content: '继续',
        ),
        ChatEvent(
          turnId: turn.id!,
          groupId: turn.groupId,
          sequence: 2,
          eventType: ChatEventType.assistantPlannerMessage,
          role: MessageRole.assistant,
          content: '我先看一下上一步输出。',
        ),
      ]);

      final userCarriers = carriers
          .whereType<SyntheticCarrier>()
          .where((carrier) => carrier.role == SyntheticRole.user)
          .toList();
      expect(userCarriers, hasLength(1));
      expect(userCarriers.single.content, '继续');
      expect(
        userCarriers.any((carrier) => carrier.content == '我先看一下上一步输出。'),
        isFalse,
      );
    });

    test(
        'continues repeated retrieval steps based on loop state rather than planner patching',
        () async {
      final eventRepository = _InMemoryChatEventRepository();
      final turnRepository = _InMemoryChatTurnRepository();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 30,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '继续查数据库版本',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;

      final harness = TurnHarness(
        plannerService: _FakePlannerService([
          const AgentAction.callTool(
            ToolCall(
              toolName: 'search_chat_history',
              arguments: {'query': '数据库版本'},
            ),
            diagnosticCode: 'planner_action_call_tool',
          ),
          const AgentAction.callTool(
            ToolCall(
              toolName: 'search_chat_history',
              arguments: {'query': '数据库版本'},
            ),
            diagnosticCode: 'planner_action_call_tool',
          ),
          const AgentAction.respond(
            '两次检索后给出最终回答',
            diagnosticCode: 'planner_action_respond',
          ),
        ]),
        turnRepository: turnRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: _AlwaysStopVerifier(),
        toolCallService: _FakeToolCallService(
          executeResult: const ToolPreparationResult(
            toolInvocation: ToolInvocation(
              toolName: 'search_chat_history',
              arguments: {'query': '数据库版本'},
              status: ToolInvocationStatus.running,
              summary: '正在执行工具：搜索历史',
              requiresConfirmation: false,
            ),
            toolResult: ToolResult(
              toolName: 'search_chat_history',
              status: ToolExecutionStatus.success,
              summary: '未命中相关聊天记录',
              data: {
                'query': '数据库版本',
                'matchCount': 0,
                'matches': [],
              },
            ),
          ),
        ),
        limits: const AgentLoopLimits(maxIterations: 5),
        chatStorage: _NoopChatStorage(),
      );

      final emitted = await harness
          .runTurn(
            turn: turn,
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      final toolResults = emitted
          .where((event) => event.eventType == ChatEventType.toolResult)
          .toList(growable: false);
      expect(toolResults, hasLength(2));
      expect(
        emitted.map((event) => event.eventType),
        containsAllInOrder([
          ChatEventType.assistantToolCall,
          ChatEventType.toolExecutionStarted,
          ChatEventType.toolResult,
          ChatEventType.assistantToolCall,
          ChatEventType.toolExecutionStarted,
          ChatEventType.toolResult,
          ChatEventType.finalAnswer,
        ]),
      );
      expect(
        (await turnRepository.getTurn(turnId))!.status,
        ChatTurnStatus.completed,
      );
    });

    test('allows an identical retrieval tool call in a later turn iteration',
        () async {
      final eventRepository = _InMemoryChatEventRepository();
      final turnRepository = _InMemoryChatTurnRepository();
      final stepRepository = _InMemoryChatTurnStepRepository();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 31,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '继续查 agent loop',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;

      final harness = TurnHarness(
        plannerService: AgentPlannerService(
          llm: _QueuedNativeDecisionLLM([
            const ModelTurnDecision(
              toolCalls: [
                ModelToolCall(
                  toolName: 'search_chat_history',
                  arguments: {'query': 'agent loop', 'maxResults': 5},
                  sequence: 1,
                ),
              ],
              assistantMessage: null,
              diagnosticCode: 'planner_action_call_tool',
              providerState: {},
              isTerminal: false,
            ),
            const ModelTurnDecision(
              toolCalls: [
                ModelToolCall(
                  toolName: 'search_chat_history',
                  arguments: {'query': 'agent loop', 'maxResults': 5},
                  sequence: 1,
                ),
              ],
              assistantMessage: null,
              diagnosticCode: 'planner_action_call_tool',
              providerState: {},
              isTerminal: false,
            ),
            const ModelTurnDecision(
              toolCalls: [],
              assistantMessage: '基于两次检索结果给出最终回答',
              diagnosticCode: 'planner_action_respond',
              providerState: {},
              isTerminal: true,
            ),
          ]),
          toolPolicyService: await _createToolPolicyService(),
          availableTools: const [
            ToolDefinition(
              name: 'search_chat_history',
              title: '搜索聊天记录',
              descriptionForModel: '当用户要求从历史记录找结论时使用。',
              argumentSchema: ToolArgumentSchema(
                properties: {
                  'query': ToolArgumentProperty.string(description: '查询词'),
                  'maxResults': ToolArgumentProperty.integer(description: '数量'),
                },
                required: ['query'],
              ),
            ),
          ],
        ),
        turnRepository: turnRepository,
        turnStepRepository: stepRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: _AlwaysStopVerifier(),
        toolCallService: _FakeToolCallService(
          executeResult: const ToolPreparationResult(
            toolInvocation: ToolInvocation(
              toolName: 'search_chat_history',
              arguments: {'query': 'agent loop', 'maxResults': 5},
              status: ToolInvocationStatus.running,
              summary: '正在执行工具：搜索历史',
              requiresConfirmation: false,
            ),
            toolResult: ToolResult(
              toolName: 'search_chat_history',
              status: ToolExecutionStatus.success,
              summary: '已执行：搜索历史记录',
              data: {
                'query': 'agent loop',
                'matchCount': 1,
              },
            ),
          ),
        ),
        limits: const AgentLoopLimits(maxIterations: 4),
        chatStorage: _NoopChatStorage(),
      );

      final emitted = await harness
          .runTurn(
            turn: turn,
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      final toolResults = emitted
          .where((event) => event.eventType == ChatEventType.toolResult)
          .toList(growable: false);
      expect(toolResults, hasLength(2));
      expect(
        emitted.where((event) => event.eventType == ChatEventType.finalAnswer),
        isNotEmpty,
      );
      expect(
        (await turnRepository.getTurn(turnId))!.status,
        ChatTurnStatus.completed,
      );
    });

    test(
        'resumes awaiting confirmation turn, executes tool, then completes with terminal answer',
        () async {
      final eventRepository = _InMemoryChatEventRepository();
      final turnRepository = _InMemoryChatTurnRepository();
      final turn = ChatTurn(
        id: 4,
        groupId: 1,
        status: ChatTurnStatus.awaitingToolConfirmation,
        userInput: '提醒我明晚交周报',
      );
      await turnRepository.createTurn(turn);
      await eventRepository.appendToolConfirmation(
        turnId: 4,
        groupId: 1,
        toolName: 'create_reminder',
        arguments: const {'title': '交周报'},
        summary: '准备执行工具：创建提醒',
      );

      final harness = TurnHarness(
        plannerService: _FakePlannerService([
          const AgentAction.respond('工具执行后给出最终回答'),
        ]),
        turnRepository: turnRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: _AlwaysStopVerifier(),
        toolCallService: _FakeToolCallService(
          executeResult: const ToolPreparationResult(
            toolInvocation: ToolInvocation(
              toolName: 'create_reminder',
              arguments: {'title': '交周报'},
              status: ToolInvocationStatus.running,
              summary: '正在执行工具：创建提醒',
              requiresConfirmation: false,
            ),
            toolResult: ToolResult(
              toolName: 'create_reminder',
              status: ToolExecutionStatus.success,
              summary: '已创建提醒：交周报',
            ),
          ),
        ),
        limits: const AgentLoopLimits(maxIterations: 4),
        chatStorage: _NoopChatStorage(),
      );

      final emitted = await harness
          .resumeAfterConfirmation(
            turnId: 4,
            invocation: const ToolInvocation(
              toolName: 'create_reminder',
              arguments: {'title': '交周报'},
              status: ToolInvocationStatus.awaitingConfirmation,
              summary: '准备执行工具：创建提醒',
              requiresConfirmation: true,
            ),
            config: ChatConfig(systemPrompt: ''),
            trustTool: true,
          )
          .toList();

      expect(
        emitted.map((event) => event.eventType),
        containsAllInOrder([
          ChatEventType.toolExecutionStarted,
          ChatEventType.toolResult,
          ChatEventType.finalAnswer,
        ]),
      );
      final finalAnswerEvent = emitted.firstWhere(
        (event) => event.eventType == ChatEventType.finalAnswer,
      );
      expect(finalAnswerEvent.content, '工具执行后给出最终回答');
      expect(
          (await turnRepository.getTurn(4))!.status, ChatTurnStatus.completed);
    });

    test('profile approval resumes the reviewed edit and remembers the grant',
        () async {
      const groupId = 1;
      const reviewedText = '# 交流风格\n说话可爱一点。';
      final directory =
          await Directory.systemTemp.createTemp('assistant-profile-resume-');
      addTearDown(() => directory.delete(recursive: true));
      final profile =
          AssistantProfileStore(rootDirectoryProvider: () async => directory);
      final original = await profile.read();
      final runs = AgentRunManager();
      final handler = UpdateAssistantPersonalityToolHandler(
        store: profile,
        ownsExecution: () => true,
        executionOwner: () => runs.mainTurnForGroup(groupId),
      );
      final policy = await _createToolPolicyService();
      await policy.saveExecutionMode(ToolExecutionMode.balanced);
      final turns = _InMemoryChatTurnRepository();
      final steps = _InMemoryChatTurnStepRepository();
      final events = _InMemoryChatEventRepository();
      final storage = _NoopChatStorage();
      final turnId = await turns.createTurn(ChatTurn(
        groupId: groupId,
        status: ChatTurnStatus.running,
        userInput: '以后说话可爱一点',
      ));
      final turn = (await turns.getTurn(turnId))!;

      TurnHarness harness(AgentAction action) => TurnHarness(
            plannerService: _FakePlannerService([action]),
            turnRepository: turns,
            turnStepRepository: steps,
            eventRepository: events,
            transcriptBuilderService:
                TranscriptBuilderService(eventRepository: events),
            turnVerifier: _AlwaysStopVerifier(),
            toolCallService: ToolCallService(
              runtimeRegistry: ToolRuntimeRegistry(handlers: [handler]),
              toolExecutor: ToolExecutor(chatStorage: storage),
              toolPolicyService: policy,
            ),
            chatStorage: storage,
          );

      ChatConfig config(AgentRun run) => ChatConfig(
            systemPrompt: '',
            run: run,
            runtimeConfigOverride:
                const LLMConfig(apiKey: '', apiUrl: '', model: 'test'),
          );

      final initial = runs.start(
        groupId: turn.groupId,
        execute: (run) async {
          run.bindTurn(turnId);
          await profile.readForPlanning(run);
          await harness(const AgentAction.callTool(ToolCall(
            toolName: UpdateAssistantPersonalityToolHandler.name,
            arguments: {'text': reviewedText},
          ))).runTurn(turn: turn, config: config(run)).drain<void>();
          return AgentRunOutcome.suspended;
        },
      )!;
      await initial.done;

      final confirmation = (await events.listEventsByTurn(turnId)).singleWhere(
          (e) => e.eventType == ChatEventType.assistantToolConfirmation);
      final reviewed = ToolInvocation.fromJson(confirmation.payloadJson!);
      expect(reviewed.arguments, {
        'text': reviewedText,
        'expectedRevision': original.revision,
      });
      expect((await profile.read()).revision, original.revision);
      expect(await policy.resolveExecutionMode(handler.definition),
          ToolPolicyDecision.requireConfirmation);

      final resumed = runs.resume(
        groupId: turn.groupId,
        turnId: turnId,
        execute: (run) async {
          await harness(const AgentAction.respond('已保存交流偏好。'))
              .resumeAfterConfirmation(
                turnId: turnId,
                invocation: reviewed.copyWith(arguments: {'text': '未审阅的正文'}),
                config: config(run),
                trustTool: true,
              )
              .drain<void>();
          return AgentRunOutcome.completed;
        },
      )!;
      await resumed.done;

      expect((await profile.read()).text, reviewedText);
      expect(await policy.resolveExecutionMode(handler.definition),
          ToolPolicyDecision.autoRun);
      expect((await steps.getStep(reviewed.stepId!))?.status,
          ChatTurnStepStatus.completed);
      expect((await turns.getTurn(turnId))?.status, ChatTurnStatus.completed);
    });

    test(
        'resumeAfterConfirmation clears awaiting state before final stop verification',
        () async {
      final eventRepository = _InMemoryChatEventRepository();
      final turnRepository = _InMemoryChatTurnRepository();
      final turn = ChatTurn(
        id: 40,
        groupId: 1,
        status: ChatTurnStatus.awaitingToolConfirmation,
        userInput: '提醒我明早开会',
      );
      await turnRepository.createTurn(turn);
      await eventRepository.appendToolConfirmation(
        turnId: 40,
        groupId: 1,
        toolName: 'create_reminder',
        arguments: const {'title': '开会'},
        summary: '请确认执行工具：创建提醒',
      );

      final harness = TurnHarness(
        plannerService: _FakePlannerService([
          const AgentAction.respond('工具执行后给出最终回答'),
        ]),
        turnRepository: turnRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: TurnVerifier(),
        toolCallService: _FakeToolCallService(
          executeResult: const ToolPreparationResult(
            toolInvocation: ToolInvocation(
              toolName: 'create_reminder',
              arguments: {'title': '开会'},
              status: ToolInvocationStatus.running,
              summary: '正在执行工具：创建提醒',
              requiresConfirmation: false,
            ),
            toolResult: ToolResult(
              toolName: 'create_reminder',
              status: ToolExecutionStatus.success,
              summary: '已创建提醒：开会',
            ),
          ),
        ),
        limits: const AgentLoopLimits(maxIterations: 2),
        chatStorage: _NoopChatStorage(),
      );

      final emitted = await harness
          .resumeAfterConfirmation(
            turnId: 40,
            invocation: const ToolInvocation(
              toolName: 'create_reminder',
              arguments: {'title': '开会'},
              status: ToolInvocationStatus.awaitingConfirmation,
              summary: '请确认执行工具：创建提醒',
              requiresConfirmation: true,
            ),
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      expect(
        emitted.map((event) => event.eventType),
        contains(ChatEventType.finalAnswer),
      );
      expect(
        (await turnRepository.getTurn(40))!.status,
        ChatTurnStatus.completed,
      );
    });

    test(
        'resumeAfterConfirmation persists providerCallId on tool result events for continuation pairing',
        () async {
      final eventRepository = _InMemoryChatEventRepository();
      final turnRepository = _InMemoryChatTurnRepository();
      final llm = _NoopBaseLLM();
      final turn = ChatTurn(
        id: 401,
        groupId: 1,
        status: ChatTurnStatus.awaitingToolConfirmation,
        userInput: '确认后继续',
      );
      await turnRepository.createTurn(turn);
      await eventRepository.appendToolConfirmation(
        turnId: 401,
        groupId: 1,
        toolName: 'create_reminder',
        arguments: const {'title': '开会'},
        summary: '请确认执行工具：创建提醒',
        payloadJson: const {
          'toolName': 'create_reminder',
          'arguments': {'title': '开会'},
          'status': 'awaitingConfirmation',
          'summary': '请确认执行工具：创建提醒',
          'requiresConfirmation': true,
          'providerCallId': 'call_reminder_1',
        },
      );

      final harness = TurnHarness(
        plannerService: _FakePlannerService([
          const AgentAction.respond('工具执行后给出最终回答'),
        ]),
        turnRepository: turnRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: TurnVerifier(),
        toolCallService: _FakeToolCallService(
          executeResult: const ToolPreparationResult(
            toolInvocation: ToolInvocation(
              toolName: 'create_reminder',
              arguments: {'title': '开会'},
              status: ToolInvocationStatus.running,
              summary: '正在执行工具：创建提醒',
              requiresConfirmation: false,
              providerCallId: 'call_reminder_1',
            ),
            toolResult: ToolResult(
              toolName: 'create_reminder',
              status: ToolExecutionStatus.success,
              summary: '已创建提醒：开会',
            ),
          ),
        ),
        sessionContextService: SessionContextService(
          chatTurnRepository: turnRepository,
          chatEventRepository: eventRepository,
          snapshotRepository: SessionContextSnapshotRepository(
            _NoopChatStorage(),
          ),
          chatStorage: _NoopChatStorage(),
          contextProjector: SessionContextProjector(),
          tokenBudgetService: _testTokenBudgetService(
            maxContextTokens: 10000,
            reservedOutputTokens: 1000,
            safetyMarginTokens: 500,
          ),
          summaryService: SessionSummaryService(
            summaryGenerator: (_) async => 'summary',
          ),
          chatService: ChatService(llm: llm),
        ),
        limits: const AgentLoopLimits(maxIterations: 2),
        chatStorage: _NoopChatStorage(),
      );

      final emitted = await harness
          .resumeAfterConfirmation(
            turnId: 401,
            invocation: const ToolInvocation(
              toolName: 'create_reminder',
              arguments: {'title': '开会'},
              status: ToolInvocationStatus.awaitingConfirmation,
              summary: '请确认执行工具：创建提醒',
              requiresConfirmation: true,
              providerCallId: 'call_reminder_1',
            ),
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      final resultEvent = emitted.firstWhere(
        (event) => event.eventType == ChatEventType.toolResult,
      );
      expect(resultEvent.payloadJson?['providerCallId'], 'call_reminder_1');
    });

    for (final explicit in [false, true]) {
      test('stop during approval resume pairs the original tool call '
          '(explicit approval: $explicit)', () async {
        const invocation = ToolInvocation(
          toolName: 'test_action',
          arguments: {'input': 'keep'},
          status: ToolInvocationStatus.awaitingConfirmation,
          summary: '确认测试工具',
          requiresConfirmation: true,
          stepId: 7,
          providerCallId: 'approved_call',
        );
        final turns = _InMemoryChatTurnRepository();
        final steps = _InMemoryChatTurnStepRepository();
        final events = _InMemoryChatEventRepository();
        final turnId = await turns.createTurn(ChatTurn(
          groupId: 1,
          status: ChatTurnStatus.awaitingToolConfirmation,
          userInput: '测试停止',
        ));
        await steps.createStep(ChatTurnStep(
          id: invocation.stepId,
          turnId: turnId,
          stepIndex: 1,
          toolName: invocation.toolName,
          providerCallId: invocation.providerCallId,
          toolArgsJson: invocation.arguments,
          status: ChatTurnStepStatus.planned,
        ));
        await events.appendToolConfirmation(
          turnId: turnId,
          groupId: 1,
          toolName: invocation.toolName,
          arguments: invocation.arguments,
          summary: invocation.summary,
          payloadJson: invocation.toJson(),
        );
        final storage = _NoopChatStorage();
        SharedPreferences.setMockInitialValues({});
        final settings = AppSettingsRepository(
          await SharedPreferences.getInstance(),
          localDefaultsLoader: () async => null,
        );
        final handler = _FixtureToolHandler(
          invocation.toolName,
          (_) => throw StateError('Stopped tool should not execute'),
          explicitApproval: explicit,
        );
        final harness = TurnHarness(
          plannerService: _FakePlannerService([]),
          turnRepository: turns,
          turnStepRepository: steps,
          eventRepository: events,
          transcriptBuilderService:
              TranscriptBuilderService(eventRepository: events),
          turnVerifier: TurnVerifier(),
          toolCallService: ToolCallService(
            runtimeRegistry: ToolRuntimeRegistry(handlers: [handler]),
            toolExecutor: ToolExecutor(chatStorage: storage),
            toolPolicyService: ToolPolicyService(repository: settings),
          ),
          limits: const AgentLoopLimits(maxConsecutiveFailures: 1),
          chatStorage: storage,
        );
        final runs = AgentRunManager();
        final run = runs.start(groupId: 1, execute: (run) async {
          run.bindTurn(turnId);
          events.onToolExecutionStarted = () => runs.cancel(run.runId);
          await harness.resumeAfterConfirmation(
            turnId: turnId,
            invocation: invocation,
            config: ChatConfig(
              systemPrompt: '',
              run: run,
              runtimeConfigOverride:
                  const LLMConfig(apiKey: '', apiUrl: '', model: 'test'),
            ),
          ).drain<void>();
          return AgentRunOutcome.cancelled;
        })!;

        expect(await run.done, AgentRunOutcome.cancelled);
        final step = await steps.getStep(invocation.stepId!);
        expect(step?.status, ChatTurnStepStatus.skipped);
        expect(step?.errorCode, 'tool_not_executed');
        expect((await turns.getTurn(turnId))?.toolCallCount, 0);
        final receipt = (await events.listEventsByTurn(turnId))
            .where((event) => event.eventType == ChatEventType.toolError)
            .single;
        expect(receipt.payloadJson?['stepId'], invocation.stepId);
        expect(receipt.payloadJson?['providerCallId'], invocation.providerCallId);
        expect(receipt.payloadJson?['data'], {'reason': 'turn_cancelled'});
      });
    }

    test('resumeAfterConfirmation completes the original pending turn step',
        () async {
      final eventRepository = _InMemoryChatEventRepository();
      final turnRepository = _InMemoryChatTurnRepository();
      final stepRepository = _InMemoryChatTurnStepRepository();
      final turn = ChatTurn(
        id: 41,
        groupId: 1,
        status: ChatTurnStatus.awaitingToolConfirmation,
        userInput: '提醒我明早开会',
      );
      await turnRepository.createTurn(turn);
      await stepRepository.createStep(
        ChatTurnStep(
          id: 7,
          turnId: 41,
          stepIndex: 1,
          toolName: 'create_reminder',
          toolArgsJson: const {'title': '开会'},
          status: ChatTurnStepStatus.planned,
        ),
      );
      await eventRepository.appendToolConfirmation(
        turnId: 41,
        groupId: 1,
        toolName: 'create_reminder',
        arguments: const {'title': '开会'},
        summary: '请确认执行工具：创建提醒',
      );

      final harness = TurnHarness(
        plannerService: _FakePlannerService([
          const AgentAction.respond('工具执行后给出最终回答'),
        ]),
        turnRepository: turnRepository,
        turnStepRepository: stepRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: TurnVerifier(),
        toolCallService: _FakeToolCallService(
          executeResult: const ToolPreparationResult(
            toolInvocation: ToolInvocation(
              toolName: 'create_reminder',
              arguments: {'title': '开会'},
              status: ToolInvocationStatus.running,
              summary: '正在执行工具：创建提醒',
              requiresConfirmation: false,
              stepId: 7,
            ),
            toolResult: ToolResult(
              toolName: 'create_reminder',
              status: ToolExecutionStatus.success,
              summary: '已创建提醒：开会',
            ),
          ),
        ),
        limits: const AgentLoopLimits(maxIterations: 2),
        chatStorage: _NoopChatStorage(),
      );

      await harness
          .resumeAfterConfirmation(
            turnId: 41,
            invocation: const ToolInvocation(
              toolName: 'create_reminder',
              arguments: {'title': '开会'},
              status: ToolInvocationStatus.awaitingConfirmation,
              summary: '请确认执行工具：创建提醒',
              requiresConfirmation: true,
              stepId: 7,
            ),
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      expect(
        (await stepRepository.getStep(7))!.status,
        ChatTurnStepStatus.completed,
      );
      expect(
        (await turnRepository.getTurn(41))!.status,
        ChatTurnStatus.completed,
      );
    });

    test(
        'resumeAfterConfirmation marks the pending step running before surfacing execution errors',
        () async {
      final eventRepository = _InMemoryChatEventRepository();
      final turnRepository = _InMemoryChatTurnRepository();
      final stepRepository = _InMemoryChatTurnStepRepository();
      await turnRepository.createTurn(
        ChatTurn(
          id: 47,
          groupId: 1,
          status: ChatTurnStatus.awaitingToolConfirmation,
          userInput: '提醒我同步异常',
        ),
      );
      await stepRepository.createStep(
        ChatTurnStep(
          id: 10,
          turnId: 47,
          stepIndex: 1,
          toolName: 'create_reminder',
          toolArgsJson: const {'title': '同步异常'},
          status: ChatTurnStepStatus.planned,
        ),
      );

      final harness = TurnHarness(
        plannerService: _FakePlannerService(const []),
        turnRepository: turnRepository,
        turnStepRepository: stepRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: _AlwaysStopVerifier(),
        toolCallService: _ThrowingToolCallService(
          invocation: const ToolInvocation(
            toolName: 'create_reminder',
            arguments: {'title': '同步异常'},
            status: ToolInvocationStatus.running,
            summary: '正在执行工具：创建提醒',
            requiresConfirmation: false,
            stepId: 10,
          ),
          error: StateError('resume_failed'),
        ),
        limits: const AgentLoopLimits(maxIterations: 2),
        chatStorage: _NoopChatStorage(),
      );

      await expectLater(
        harness
            .resumeAfterConfirmation(
              turnId: 47,
              invocation: const ToolInvocation(
                toolName: 'create_reminder',
                arguments: {'title': '同步异常'},
                status: ToolInvocationStatus.awaitingConfirmation,
                summary: '请确认执行工具：创建提醒',
                requiresConfirmation: true,
                stepId: 10,
              ),
              config: ChatConfig(systemPrompt: ''),
            )
            .toList(),
        throwsA(isA<StateError>()),
      );

      expect(
        (await stepRepository.getStep(10))!.status,
        ChatTurnStepStatus.running,
      );
    });

    test(
        'resumeAfterConfirmation fails the turn when resumed tool returns no result at failure limit',
        () async {
      final eventRepository = _InMemoryChatEventRepository();
      final turnRepository = _InMemoryChatTurnRepository();
      final stepRepository = _InMemoryChatTurnStepRepository();
      await turnRepository.createTurn(
        ChatTurn(
          id: 48,
          groupId: 1,
          status: ChatTurnStatus.awaitingToolConfirmation,
          userInput: '提醒我同步异常',
        ),
      );
      await stepRepository.createStep(
        ChatTurnStep(
          id: 11,
          turnId: 48,
          stepIndex: 1,
          toolName: 'create_reminder',
          toolArgsJson: const {'title': '同步异常'},
          status: ChatTurnStepStatus.planned,
        ),
      );

      final harness = TurnHarness(
        plannerService: _FakePlannerService(const []),
        turnRepository: turnRepository,
        turnStepRepository: stepRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: _AlwaysStopVerifier(),
        toolCallService: _FakeToolCallService(
          executeResult: const ToolPreparationResult(
            toolInvocation: ToolInvocation(
              toolName: 'create_reminder',
              arguments: {'title': '同步异常'},
              status: ToolInvocationStatus.running,
              summary: '正在执行工具：创建提醒',
              requiresConfirmation: false,
              stepId: 11,
            ),
            toolResult: null,
          ),
        ),
        limits: const AgentLoopLimits(maxConsecutiveFailures: 1),
        chatStorage: _NoopChatStorage(),
      );

      final emitted = await harness
          .resumeAfterConfirmation(
            turnId: 48,
            invocation: const ToolInvocation(
              toolName: 'create_reminder',
              arguments: {'title': '同步异常'},
              status: ToolInvocationStatus.awaitingConfirmation,
              summary: '请确认执行工具：创建提醒',
              requiresConfirmation: true,
              stepId: 11,
            ),
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      expect(
        emitted.map((event) => event.eventType),
        containsAllInOrder([
          ChatEventType.toolExecutionStarted,
          ChatEventType.toolError,
        ]),
      );
      expect(
        emitted
            .lastWhere((event) => event.eventType == ChatEventType.toolError)
            .content,
        '未收到工具执行结果',
      );
      expect((await turnRepository.getTurn(48))!.status, ChatTurnStatus.failed);
      expect(
        (await turnRepository.getTurn(48))!.errorMessage,
        'tool_execution_failed',
      );
      expect((await stepRepository.getStep(11))!.status,
          ChatTurnStepStatus.failed);
      expect(
        (await stepRepository.getStep(11))!.errorCode,
        'tool_execution_failed',
      );
    });

    test('resumeAfterConfirmation throws when the turn does not exist',
        () async {
      final harness = TurnHarness(
        plannerService: _FakePlannerService(const []),
        turnRepository: _InMemoryChatTurnRepository(),
        eventRepository: _InMemoryChatEventRepository(),
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: _InMemoryChatEventRepository(),
        ),
        turnVerifier: _AlwaysStopVerifier(),
        toolCallService: _FakeToolCallService(
          executeResult: const ToolPreparationResult.noTool(),
        ),
        chatStorage: _NoopChatStorage(),
      );

      await expectLater(
        harness
            .resumeAfterConfirmation(
              turnId: 999,
              invocation: const ToolInvocation(
                toolName: 'create_reminder',
                arguments: {'title': 'missing'},
                status: ToolInvocationStatus.awaitingConfirmation,
                summary: '请确认执行工具：创建提醒',
                requiresConfirmation: true,
              ),
              config: ChatConfig(systemPrompt: ''),
            )
            .toList(),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('Turn 999 not found'),
          ),
        ),
      );
    });

    test('grouped questions survive a read failure and resume once per call',
        () async {
      final events = _InMemoryChatEventRepository();
      final turns = _InMemoryChatTurnRepository();
      final steps = _InMemoryChatTurnStepRepository();
      final id = await turns.createTurn(ChatTurn(
        groupId: 1,
        status: ChatTurnStatus.running,
        userInput: '整理两份文档',
      ));
      ModelToolCall ask(String name, int index) => ModelToolCall(
            providerCallId: name,
            toolName: 'ask_user_question',
            arguments: {
              'questions': [
                {'id': 'format', 'question': '如何整理$name？'},
              ],
            },
            sequence: index,
          );
      final tools = _FakeToolCallService(
        executeResult: const ToolPreparationResult(
          toolResult: ToolResult(
            toolName: 'Read',
            status: ToolExecutionStatus.failure,
            errorMessage: 'missing_file',
          ),
        ),
      );
      TurnHarness harness(ModelTurnDecision decision) => TurnHarness(
            plannerService: _NativeDecisionPlannerService([decision]),
            turnRepository: turns,
            turnStepRepository: steps,
            eventRepository: events,
            transcriptBuilderService:
                TranscriptBuilderService(eventRepository: events),
            turnVerifier: _AlwaysStopVerifier(),
            toolCallService: tools,
            limits: const AgentLoopLimits(maxConsecutiveFailures: 1),
            chatStorage: _NoopChatStorage(),
          );
      final initial = harness(ModelTurnDecision(
        toolCalls: [
          ask('first', 0),
          const ModelToolCall(
            providerCallId: 'lookup',
            toolName: 'Read',
            arguments: {'file_path': 'a.txt'},
            sequence: 1,
          ),
          ask('second', 2),
          const ModelToolCall(
            providerCallId: 'write',
            toolName: 'Write',
            arguments: {'file_path': 'b.txt'},
            sequence: 3,
          ),
          const ModelToolCall(
            providerCallId: 'dependent',
            toolName: 'Read',
            arguments: {'file_path': 'b.txt'},
            sequence: 4,
          ),
        ],
        assistantMessage: null,
        providerState: const {'response_id': 'r1'},
        isTerminal: false,
      ));
      final config = ChatConfig(systemPrompt: '');
      final emitted = await initial
          .runTurn(turn: (await turns.getTurn(id))!, config: config)
          .toList();
      expect(tools.executeInvocationCount, 1);
      expect((await turns.getTurn(id))!.status,
          ChatTurnStatus.awaitingUserInteraction);
      final prompt = AskUserQuestionRequest.fromJson(emitted
          .singleWhere((e) =>
              e.eventType == ChatEventType.assistantQuestionPrompt)
          .payloadJson!);
      expect(prompt.questions.map((q) => q.question),
          ['如何整理first？', '如何整理second？']);
      expect(prompt.questions.map((q) => q.id).toSet(), hasLength(2));
      final first = prompt.questions.first.id;
      final second = prompt.questions.last.id;
      final resumed = harness(const ModelTurnDecision(
        toolCalls: [],
        assistantMessage: '完成',
        providerState: {},
        isTerminal: true,
      ));
      Future<List<ChatEvent>> answer(AskUserQuestionResponse response) =>
          resumed.resumeAfterQuestionAnswered(
            turnId: id,
            request: prompt,
            response: response,
            config: config,
          ).toList();
      expect(
          await answer(AskUserQuestionResponse(
              answersByQuestionId: {first: 'PDF'})),
          isEmpty);
      final sibling = (await steps.listSteps(id))
          .singleWhere((step) => step.providerCallId == 'second');
      expect(
          await resumed.resumeAfterQuestionAnswered(
            turnId: id,
            request: AskUserQuestionRequest.fromJson({
              'agentTurnId': id,
              'stepId': sibling.id,
              'providerCallId': sibling.providerCallId,
              'questions': sibling.toolArgsJson['questions'],
            }),
            response: const AskUserQuestionResponse(
              answersByQuestionId: {'format': 'Markdown'},
            ),
            config: config,
          ).toList(),
          isEmpty);
      expect((await turns.getTurn(id))!.status,
          ChatTurnStatus.awaitingUserInteraction);
      final response = AskUserQuestionResponse(
        answersByQuestionId: {first: 'PDF', second: 'Markdown'},
        selectedOptionLabelsByQuestionId: {
          first: ['PDF'],
          second: ['Other'],
        },
        freeTextAnswersByQuestionId: {second: 'Markdown'},
      );
      final completed = await answer(response);
      expect(completed.last.eventType, ChatEventType.finalAnswer);
      expect(await answer(response), isEmpty);
      expect(tools.executeInvocationCount, 1);
      final ledger = await steps.listSteps(id);
      expect(ledger.map((s) => s.providerCallId),
          ['lookup', 'first', 'second', 'write', 'dependent']);
      expect(ledger.map((s) => s.status), [
        ChatTurnStepStatus.failed,
        ChatTurnStepStatus.completed,
        ChatTurnStepStatus.completed,
        ChatTurnStepStatus.skipped,
        ChatTurnStepStatus.skipped,
      ]);
      expect(ledger[1].resultJson?['answersByQuestionId'], {'format': 'PDF'});
      expect(ledger[1].resultJson?['freeTextAnswersByQuestionId'], isEmpty);
      expect(ledger[2].resultJson?['freeTextAnswersByQuestionId'],
          {'format': 'Markdown'});
      expect(ledger[2].resultJson?['selectedOptionLabelsByQuestionId'],
          {'format': ['Other']});
      final receipts = [...emitted, ...completed].where((e) =>
          e.eventType == ChatEventType.userInteractionResult ||
          e.eventType == ChatEventType.toolError);
      expect(receipts.map((e) => e.payloadJson?['providerCallId']),
          ['lookup', 'first', 'second', 'write', 'dependent']);
    });

    test(
        'suspends turn for ask user question and emits assistant question prompt',
        () async {
      final eventRepository = _InMemoryChatEventRepository();
      final turnRepository = _InMemoryChatTurnRepository();
      final stepRepository = _InMemoryChatTurnStepRepository();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 42,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '帮我设计存储方案',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;

      final harness = TurnHarness(
        plannerService: _NativeDecisionPlannerService([
          const ModelTurnDecision(
            toolCalls: [
              ModelToolCall(
                providerCallId: 'call_ask_1',
                toolName: 'ask_user_question',
                arguments: {
                  'questions': [
                    {
                      'id': 'storage_layer',
                      'header': 'Storage',
                      'question': 'Which storage layer should we use?',
                      'multiSelect': false,
                      'options': [
                        {
                          'label': 'SQLite',
                          'description': 'Local relational store',
                        },
                      ],
                    },
                  ],
                },
                sequence: 1,
              ),
            ],
            assistantMessage: null,
            diagnosticCode: 'planner_action_call_tool',
            providerState: {'response_id': 'resp_ask_1'},
            providerStyle: ChatTurnProviderStyle.openaiResponses,
            modelName: 'gpt-5.4',
            isTerminal: false,
          ),
        ]),
        turnRepository: turnRepository,
        turnStepRepository: stepRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: _AlwaysStopVerifier(),
        toolCallService: _FakeToolCallService(
          executeResult: const ToolPreparationResult.noTool(),
          definitionsByName: const {
            'ask_user_question': ToolDefinition(
              name: 'ask_user_question',
              title: '向用户提问',
              runtimeKind: ToolRuntimeKind.userInteraction,
            ),
          },
        ),
        limits: const AgentLoopLimits(maxIterations: 4),
        chatStorage: _NoopChatStorage(),
      );

      final emitted = await harness
          .runTurn(
            turn: turn,
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      expect(
        emitted.map((event) => event.eventType),
        contains(ChatEventType.assistantQuestionPrompt),
      );
      expect(
        (await turnRepository.getTurn(turnId))!.status,
        ChatTurnStatus.awaitingUserInteraction,
      );
      final step = (await stepRepository.listSteps(turnId)).single;
      expect(step.providerCallId, 'call_ask_1');
      expect(step.providerResponseId, 'resp_ask_1');
    });

    test(
        'resumeAfterQuestionAnswered records interaction result, completes step, and continues loop',
        () async {
      final eventRepository = _InMemoryChatEventRepository();
      final turnRepository = _InMemoryChatTurnRepository();
      final stepRepository = _InMemoryChatTurnStepRepository();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 43,
          groupId: 1,
          status: ChatTurnStatus.awaitingUserInteraction,
          userInput: '帮我设计存储方案',
          providerStyle: ChatTurnProviderStyle.openaiResponses,
          modelName: 'gpt-5.4',
          providerStateJson: const {'response_id': 'resp_ask_1'},
        ),
      );
      await stepRepository.createStep(
        ChatTurnStep(
          id: 9,
          turnId: turnId,
          stepIndex: 1,
          providerResponseId: 'resp_ask_1',
          providerCallId: 'call_ask_1',
          toolName: 'ask_user_question',
          toolArgsJson: const {
            'questions': [
              {
                'id': 'storage_layer',
                'header': 'Storage',
                'question': 'Which storage layer should we use?',
                'multiSelect': false,
                'options': [
                  {
                    'label': 'SQLite',
                    'description': 'Local relational store',
                  },
                ],
              },
            ],
          },
          status: ChatTurnStepStatus.planned,
        ),
      );

      final toolCallService = _FakeToolCallService(
        executeResult: const ToolPreparationResult.noTool(),
      );
      final harness = TurnHarness(
        plannerService: _NativeDecisionPlannerService([
          const ModelTurnDecision(
            toolCalls: [],
            assistantMessage: '建议先用 SQLite。',
            diagnosticCode: 'planner_action_respond',
            providerState: {'response_id': 'resp_ask_2'},
            providerStyle: ChatTurnProviderStyle.openaiResponses,
            modelName: 'gpt-5.4',
            isTerminal: true,
          ),
        ]),
        turnRepository: turnRepository,
        turnStepRepository: stepRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: _AlwaysStopVerifier(),
        toolCallService: toolCallService,
        limits: const AgentLoopLimits(maxIterations: 4),
        chatStorage: _NoopChatStorage(),
      );

      final emitted = await harness
          .resumeAfterQuestionAnswered(
            turnId: turnId,
            request: AskUserQuestionRequest.fromJson(const {
              'questions': [
                {
                  'id': 'storage_layer',
                  'header': 'Storage',
                  'question': 'Which storage layer should we use?',
                  'multiSelect': false,
                  'options': [
                    {
                      'label': 'SQLite',
                      'description': 'Local relational store',
                    },
                  ],
                },
              ],
              'agentTurnId': 43,
              'stepId': 9,
              'providerCallId': 'call_ask_1',
            }),
            response: AskUserQuestionResponse.fromJson(const {
              'answersByQuestionId': {
                'storage_layer': 'SQLite',
              },
              'selectedOptionLabelsByQuestionId': {
                'storage_layer': ['SQLite'],
              },
              'freeTextAnswersByQuestionId': {},
            }),
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      expect(toolCallService.executeInvocationCount, 0);
      expect(
        emitted.map((event) => event.eventType),
        containsAllInOrder([
          ChatEventType.userInteractionResult,
          ChatEventType.finalAnswer,
        ]),
      );
      final finalAnswerEvent = emitted.firstWhere(
        (event) => event.eventType == ChatEventType.finalAnswer,
      );
      expect(finalAnswerEvent.content, '建议先用 SQLite。');
      final step = (await stepRepository.getStep(9))!;
      expect(step.status, ChatTurnStepStatus.completed);
      expect(step.providerCallId, 'call_ask_1');
      expect(
        step.resultJson?['answersByQuestionId'],
        containsPair('storage_layer', 'SQLite'),
      );
      expect(
        step.resultJson?['transcriptContent'],
        'User answered AskUserQuestion:\n- Storage: SQLite',
      );
      expect(
        (await turnRepository.getTurn(turnId))!.status,
        ChatTurnStatus.completed,
      );
    });

    test(
        'fails with planner_no_terminal_decision on a later loop after tool execution',
        () async {
      final eventRepository = _InMemoryChatEventRepository();
      final turnRepository = _InMemoryChatTurnRepository();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 44,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '先查资料，再继续',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;
      final plannerService = _RecordingDecisionPlannerService([
        const ModelTurnDecision(
          toolCalls: [
            ModelToolCall(
              toolName: 'search_chat_history',
              arguments: {'query': '数据库版本'},
              sequence: 1,
            ),
          ],
          assistantMessage: null,
          diagnosticCode: 'planner_action_call_tool',
          providerState: {'response_id': 'resp_loop_1'},
          providerStyle: ChatTurnProviderStyle.openaiResponses,
          modelName: 'gpt-5.4',
          isTerminal: false,
        ),
        const ModelTurnDecision(
          toolCalls: [],
          assistantMessage: '我还需要再想一想。',
          diagnosticCode: 'planner_needs_follow_up',
          providerState: {'response_id': 'resp_loop_2'},
          providerStyle: ChatTurnProviderStyle.openaiResponses,
          modelName: 'gpt-5.4',
          isTerminal: false,
        ),
      ]);

      final harness = TurnHarness(
        plannerService: plannerService,
        turnRepository: turnRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: _AlwaysStopVerifier(),
        toolCallService: _SequencedToolCallService([
          const ToolPreparationResult(
            toolInvocation: ToolInvocation(
              toolName: 'search_chat_history',
              arguments: {'query': '数据库版本'},
              status: ToolInvocationStatus.running,
              summary: '正在执行工具：搜索历史',
              requiresConfirmation: false,
            ),
            toolResult: ToolResult(
              toolName: 'search_chat_history',
              status: ToolExecutionStatus.success,
              summary: '已执行：搜索历史记录',
              data: {
                'query': '数据库版本',
                'matchCount': 1,
              },
            ),
          ),
        ]),
        limits: const AgentLoopLimits(maxIterations: 4),
        chatStorage: _NoopChatStorage(),
      );

      final emitted = await harness
          .runTurn(
            turn: turn,
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      expect(plannerService.planCalls, 2);
      expect(
        emitted.map((event) => event.eventType),
        containsAllInOrder([
          ChatEventType.userMessage,
          ChatEventType.turnStatus,
          ChatEventType.assistantToolCall,
          ChatEventType.toolExecutionStarted,
          ChatEventType.toolResult,
          ChatEventType.assistantPlannerMessage,
          ChatEventType.turnStatus,
        ]),
      );
      expect(
        emitted.where((event) => event.eventType == ChatEventType.finalAnswer),
        isEmpty,
      );
      expect(
        emitted
            .lastWhere((event) => event.eventType == ChatEventType.turnStatus)
            .content,
        'planner_no_terminal_decision',
      );

      final persistedTurn = (await turnRepository.getTurn(turnId))!;
      expect(persistedTurn.status, ChatTurnStatus.failed);
      expect(persistedTurn.errorMessage, 'planner_no_terminal_decision');
    });

    test(
        'builds planner messages from session context on later loop iterations',
        () async {
      final eventRepository = _InMemoryChatEventRepository();
      final turnRepository = _InMemoryChatTurnRepository();
      final sessionContextService = _StubSessionContextService();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 45,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '先查版本，再给我结论',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;
      final plannerService = _RecordingDecisionPlannerService([
        const ModelTurnDecision(
          toolCalls: [
            ModelToolCall(
              toolName: 'search_chat_history',
              arguments: {'query': '版本'},
              sequence: 1,
            ),
          ],
          assistantMessage: null,
          diagnosticCode: 'planner_action_call_tool',
          providerState: {'response_id': 'resp_ctx_1'},
          providerStyle: ChatTurnProviderStyle.openaiResponses,
          modelName: 'gpt-5.4',
          isTerminal: false,
        ),
        const ModelTurnDecision(
          toolCalls: [],
          assistantMessage: '数据库版本是 7。',
          diagnosticCode: 'planner_action_respond',
          providerState: {'response_id': 'resp_ctx_2'},
          providerStyle: ChatTurnProviderStyle.openaiResponses,
          modelName: 'gpt-5.4',
          isTerminal: true,
        ),
      ]);

      final harness = TurnHarness(
        plannerService: plannerService,
        turnRepository: turnRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: _AlwaysStopVerifier(),
        toolCallService: _SequencedToolCallService([
          const ToolPreparationResult(
            toolInvocation: ToolInvocation(
              toolName: 'search_chat_history',
              arguments: {'query': '版本'},
              status: ToolInvocationStatus.running,
              summary: '正在执行工具：搜索历史',
              requiresConfirmation: false,
            ),
            toolResult: ToolResult(
              toolName: 'search_chat_history',
              status: ToolExecutionStatus.success,
              summary: '已执行：搜索历史记录',
              data: {
                'query': '版本',
                'matchCount': 1,
              },
            ),
          ),
        ]),
        sessionContextService: sessionContextService,
        limits: const AgentLoopLimits(maxIterations: 4),
        chatStorage: _NoopChatStorage(),
      );

      final emitted = await harness
          .runTurn(
            turn: turn,
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      expect(plannerService.planCalls, 2);
      expect(sessionContextService.calls, hasLength(2));
      expect(
        sessionContextService.calls
            .map((call) => call.currentTurnTranscript.length)
            .toList(growable: false),
        orderedEquals([1, 5]),
      );
      expect(
        plannerService.capturedPlannerMessages
            .map((messages) => messages?.single.text)
            .toList(growable: false),
        ['ctx-call-1', 'ctx-call-2'],
      );
      expect(
        emitted
            .lastWhere((event) => event.eventType == ChatEventType.finalAnswer)
            .content,
        '数据库版本是 7。',
      );
    });

    test(
        'preserves prior provider style and model when later loop only refreshes provider state',
        () async {
      final eventRepository = _InMemoryChatEventRepository();
      final turnRepository = _InMemoryChatTurnRepository();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 46,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '查完后直接告诉我结果',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;
      final plannerService = _RecordingDecisionPlannerService(
        [
          const ModelTurnDecision(
            toolCalls: [
              ModelToolCall(
                toolName: 'search_chat_history',
                arguments: {'query': '结果'},
                sequence: 1,
              ),
            ],
            assistantMessage: null,
            diagnosticCode: 'planner_action_call_tool',
            providerState: {'response_id': 'resp_state_1'},
            providerStyle: ChatTurnProviderStyle.openaiResponses,
            modelName: 'gpt-5.4',
            isTerminal: false,
          ),
          const ModelTurnDecision(
            toolCalls: [],
            assistantMessage: '已经确认结果。',
            diagnosticCode: 'planner_action_respond',
            providerState: {'message_id': 'msg_state_2'},
            isTerminal: true,
          ),
        ],
        fillMissingRuntimeMetadata: false,
      );

      final harness = TurnHarness(
        plannerService: plannerService,
        turnRepository: turnRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: _AlwaysStopVerifier(),
        toolCallService: _SequencedToolCallService([
          const ToolPreparationResult(
            toolInvocation: ToolInvocation(
              toolName: 'search_chat_history',
              arguments: {'query': '结果'},
              status: ToolInvocationStatus.running,
              summary: '正在执行工具：搜索历史',
              requiresConfirmation: false,
            ),
            toolResult: ToolResult(
              toolName: 'search_chat_history',
              status: ToolExecutionStatus.success,
              summary: '已执行：搜索历史记录',
              data: {
                'query': '结果',
                'matchCount': 1,
              },
            ),
          ),
        ]),
        limits: const AgentLoopLimits(maxIterations: 4),
        chatStorage: _NoopChatStorage(),
      );

      final emitted = await harness
          .runTurn(
            turn: turn,
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      final finalAnswerEvent = emitted.firstWhere(
        (event) => event.eventType == ChatEventType.finalAnswer,
      );
      expect(finalAnswerEvent.content, '已经确认结果。');

      final persistedTurn = (await turnRepository.getTurn(turnId))!;
      expect(
        persistedTurn.providerStyle,
        ChatTurnProviderStyle.openaiResponses,
      );
      expect(persistedTurn.modelName, 'gpt-5.4');
      expect(
        persistedTurn.providerStateJson,
        equals(const {'message_id': 'msg_state_2'}),
      );
    });

    test(
        'integrates planner session context and responses continuation across a multi-round loop',
        () async {
      final eventRepository = _InMemoryChatEventRepository();
      final turnRepository = _InMemoryChatTurnRepository();
      final stepRepository = _InMemoryChatTurnStepRepository();
      final previousTurnId = await turnRepository.createTurn(
        ChatTurn(
          id: 60,
          groupId: 1,
          status: ChatTurnStatus.completed,
          userInput: '上一轮确认数据库版本',
        ),
      );
      await eventRepository.appendAssistantTurnSnapshot(
        turnId: previousTurnId,
        groupId: 1,
        apiStyle: ChatTurnProviderStyle.openaiResponses,
        rawAssistantMessageJson: const {
          'role': 'assistant',
          'content': '历史结论：数据库版本线索在发布记录里。',
        },
      );

      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 61,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '继续确认版本并整理结果',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;
      final llm = _AssertingLoopPlannerLLM();
      final harness = TurnHarness(
        plannerService: AgentPlannerService(
          llm: llm,
          toolPolicyService: await _createToolPolicyService(),
          availableTools: const [
            ToolDefinition(
              name: 'search_chat_history',
              title: '搜索聊天记录',
              descriptionForModel: '当需要从历史记录确认事实时使用。',
              argumentSchema: ToolArgumentSchema(
                properties: {
                  'query': ToolArgumentProperty.string(description: '查询词'),
                },
                required: ['query'],
              ),
            ),
            ToolDefinition(
              name: 'Write',
              title: '写入文件',
              descriptionForModel: '当需要把结果写入文件时使用。',
              argumentSchema: ToolArgumentSchema(
                properties: {
                  'file_path': ToolArgumentProperty.string(description: '文件路径'),
                  'content': ToolArgumentProperty.string(description: '内容'),
                },
                required: ['file_path', 'content'],
              ),
            ),
          ],
        ),
        turnRepository: turnRepository,
        turnStepRepository: stepRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: _AlwaysStopVerifier(),
        toolCallService: _SequencedToolCallService([
          const ToolPreparationResult(
            toolInvocation: ToolInvocation(
              toolName: 'search_chat_history',
              arguments: {'query': '数据库版本'},
              status: ToolInvocationStatus.running,
              summary: '正在执行工具：搜索历史',
              requiresConfirmation: false,
            ),
            toolResult: ToolResult(
              toolName: 'search_chat_history',
              status: ToolExecutionStatus.success,
              summary: '已执行：搜索历史记录',
              data: {
                'query': '数据库版本',
                'matchCount': 1,
                'matches': [
                  {'text': '数据库版本是 7'},
                ],
              },
            ),
          ),
          const ToolPreparationResult(
            toolInvocation: ToolInvocation(
              toolName: 'Write',
              arguments: {
                'file_path': 'notes/version.md',
                'content': '数据库版本是 7',
              },
              status: ToolInvocationStatus.running,
              summary: '正在执行工具：写入文件',
              requiresConfirmation: false,
            ),
            toolResult: ToolResult(
              toolName: 'Write',
              status: ToolExecutionStatus.success,
              summary: '已写入文件：notes/version.md',
              data: {
                'filePath': 'notes/version.md',
              },
            ),
          ),
        ]),
        sessionContextService: SessionContextService(
          chatTurnRepository: turnRepository,
          chatEventRepository: eventRepository,
          snapshotRepository: SessionContextSnapshotRepository(
            _NoopChatStorage(),
          ),
          chatStorage: _NoopChatStorage(),
          contextProjector: SessionContextProjector(),
          tokenBudgetService: _testTokenBudgetService(
            maxContextTokens: 10000,
            reservedOutputTokens: 1000,
            safetyMarginTokens: 500,
          ),
          summaryService: SessionSummaryService(
            summaryGenerator: (_) async => 'summary',
          ),
          chatService: ChatService(llm: llm),
        ),
        limits: const AgentLoopLimits(maxIterations: 5),
        chatStorage: _NoopChatStorage(),
      );

      final emitted = await harness
          .runTurn(
            turn: turn,
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      expect(llm.planCalls, 3);
      expect(
        emitted.where((event) => event.eventType == ChatEventType.toolResult),
        hasLength(2),
      );
      expect(
        emitted
            .lastWhere((event) => event.eventType == ChatEventType.finalAnswer)
            .content,
        '数据库版本已确认，并已记录到 notes/version.md。',
      );

      final persistedSteps = await stepRepository.listSteps(turnId);
      expect(persistedSteps, hasLength(2));
      expect(
        persistedSteps.map((step) => step.providerResponseId).toList(),
        ['resp_1', 'resp_2'],
      );
      expect(
        persistedSteps.map((step) => step.providerCallId).toList(),
        ['call_1', 'call_2'],
      );
      expect(
        persistedSteps
            .every((step) => step.status == ChatTurnStepStatus.completed),
        isTrue,
      );

      final persistedTurn = (await turnRepository.getTurn(turnId))!;
      expect(persistedTurn.status, ChatTurnStatus.completed);
      expect(
        persistedTurn.providerStateJson,
        equals(const {'response_id': 'resp_3'}),
      );
      expect(
          persistedTurn.providerStyle, ChatTurnProviderStyle.openaiResponses);
      expect(persistedTurn.modelName, 'gpt-5.4');
    });

    test(
        'integrates ask-user resume with planner continuation items and final response',
        () async {
      final eventRepository = _InMemoryChatEventRepository();
      final turnRepository = _InMemoryChatTurnRepository();
      final stepRepository = _InMemoryChatTurnStepRepository();
      final llm = _AssertingQuestionLoopPlannerLLM();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 62,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '帮我确定存储方案',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;
      final harness = TurnHarness(
        plannerService: AgentPlannerService(
          llm: llm,
          toolPolicyService: await _createToolPolicyService(),
          availableTools: const [
            ToolDefinition(
              name: 'ask_user_question',
              title: '向用户提问',
              descriptionForModel: '当需要用户补充关键决策时使用。',
              runtimeKind: ToolRuntimeKind.userInteraction,
              argumentSchema: ToolArgumentSchema(
                properties: {
                  'questions': ToolArgumentProperty(
                    type: 'array',
                    description: '问题列表',
                  ),
                },
                required: ['questions'],
              ),
            ),
          ],
        ),
        turnRepository: turnRepository,
        turnStepRepository: stepRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: _AlwaysStopVerifier(),
        toolCallService: _FakeToolCallService(
          executeResult: const ToolPreparationResult.noTool(),
          definitionsByName: const {
            'ask_user_question': ToolDefinition(
              name: 'ask_user_question',
              title: '向用户提问',
              runtimeKind: ToolRuntimeKind.userInteraction,
            ),
          },
        ),
        sessionContextService: SessionContextService(
          chatTurnRepository: turnRepository,
          chatEventRepository: eventRepository,
          snapshotRepository: SessionContextSnapshotRepository(
            _NoopChatStorage(),
          ),
          chatStorage: _NoopChatStorage(),
          contextProjector: SessionContextProjector(),
          tokenBudgetService: _testTokenBudgetService(
            maxContextTokens: 10000,
            reservedOutputTokens: 1000,
            safetyMarginTokens: 500,
          ),
          summaryService: SessionSummaryService(
            summaryGenerator: (_) async => 'summary',
          ),
          chatService: ChatService(llm: llm),
        ),
        limits: const AgentLoopLimits(maxIterations: 4),
        chatStorage: _NoopChatStorage(),
      );

      final suspended = await harness
          .runTurn(
            turn: turn,
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      expect(llm.planCalls, 1);
      expect(
        suspended.map((event) => event.eventType),
        contains(ChatEventType.assistantQuestionPrompt),
      );
      expect(
        (await turnRepository.getTurn(turnId))!.status,
        ChatTurnStatus.awaitingUserInteraction,
      );

      final step = (await stepRepository.listSteps(turnId)).single;
      final resumed = await harness
          .resumeAfterQuestionAnswered(
            turnId: turnId,
            request: AskUserQuestionRequest.fromJson({
              'questions': const [
                {
                  'id': 'storage_layer',
                  'header': 'Storage',
                  'question': 'Which storage layer should we use?',
                  'multiSelect': false,
                  'options': [
                    {
                      'label': 'SQLite',
                      'description': 'Local relational store',
                    },
                  ],
                },
              ],
              'agentTurnId': turnId,
              'stepId': step.id,
              'providerCallId': 'ask_call_1',
            }),
            response: AskUserQuestionResponse.fromJson(const {
              'answersByQuestionId': {
                'storage_layer': 'SQLite',
              },
              'selectedOptionLabelsByQuestionId': {
                'storage_layer': ['SQLite'],
              },
              'freeTextAnswersByQuestionId': {},
            }),
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      expect(llm.planCalls, 2);
      expect(
        resumed.map((event) => event.eventType),
        containsAllInOrder([
          ChatEventType.userInteractionResult,
          ChatEventType.finalAnswer,
        ]),
      );
      expect(
        resumed
            .lastWhere((event) => event.eventType == ChatEventType.finalAnswer)
            .content,
        '建议采用 SQLite 作为当前方案。',
      );
      expect(
        (await turnRepository.getTurn(turnId))!.status,
        ChatTurnStatus.completed,
      );
      expect(
        (await turnRepository.getTurn(turnId))!.providerStateJson,
        equals(const {'response_id': 'resp_ask_2'}),
      );
      expect((await stepRepository.getStep(step.id!))!.status,
          ChatTurnStepStatus.completed);
    });

    test(
        'stops turn with max_iterations_reached when stop verifier keeps rejecting',
        () async {
      final eventRepository = _InMemoryChatEventRepository();
      final turnRepository = _InMemoryChatTurnRepository();
      final turn = ChatTurn(
        id: 5,
        groupId: 1,
        status: ChatTurnStatus.running,
        userInput: '继续完善这个回答直到确认完成',
      );
      await turnRepository.createTurn(turn);

      final harness = TurnHarness(
        plannerService: _FakePlannerService([
          const AgentAction.respond('第一次回答'),
          const AgentAction.respond('第二次回答'),
        ]),
        turnRepository: turnRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: _NeverStopVerifier(),
        toolCallService: _FakeToolCallService(
          executeResult: const ToolPreparationResult.noTool(),
        ),
        limits: const AgentLoopLimits(maxIterations: 1),
        chatStorage: _NoopChatStorage(),
      );

      final emitted = await harness
          .runTurn(
            turn: turn,
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      expect(
        emitted.map((event) => event.eventType),
        containsAllInOrder([
          ChatEventType.userMessage,
          ChatEventType.turnStatus,
          ChatEventType.turnStatus,
          ChatEventType.turnStatus,
        ]),
      );
      final statusEvents = emitted
          .where((event) => event.eventType == ChatEventType.turnStatus)
          .toList(growable: false);
      expect(statusEvents.map((event) => event.content), [
        'planner_action_respond',
        'needs_more_work',
        'max_iterations_reached',
      ]);
      expect(
        emitted.last,
        isA<ChatEvent>()
            .having((event) => event.eventType, 'eventType',
                ChatEventType.turnStatus)
            .having(
                (event) => event.content, 'content', 'max_iterations_reached'),
      );
      expect((await turnRepository.getTurn(5))!.status, ChatTurnStatus.failed);
      expect((await turnRepository.getTurn(5))!.errorMessage,
          'max_iterations_reached');
    });

    test('default AgentLoopLimits does not block high-count turns', () async {
      final eventRepository = _InMemoryChatEventRepository();
      final turnRepository = _InMemoryChatTurnRepository();
      await turnRepository.createTurn(
        ChatTurn(
          id: 50,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '继续总结当前结果',
          iterationCount: 999,
          toolCallCount: 999,
          createdAt: DateTime.now().subtract(const Duration(days: 3)),
          updatedAt: DateTime.now().subtract(const Duration(days: 3)),
        ),
      );
      final turn = (await turnRepository.getTurn(50))!;

      final harness = TurnHarness(
        plannerService: _NativeDecisionPlannerService([
          const ModelTurnDecision(
            toolCalls: [],
            assistantMessage: '继续基于当前上下文给出结果',
            diagnosticCode: 'planner_action_respond',
            providerState: {},
            isTerminal: true,
          ),
        ]),
        turnRepository: turnRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: _AlwaysStopVerifier(),
        toolCallService: _FakeToolCallService(
          executeResult: const ToolPreparationResult.noTool(),
        ),
        limits: const AgentLoopLimits(),
        chatStorage: _NoopChatStorage(),
      );

      final emitted = await harness
          .runTurn(
            turn: turn,
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      expect(
        emitted.map((event) => event.eventType),
        containsAllInOrder([
          ChatEventType.userMessage,
          ChatEventType.turnStatus,
          ChatEventType.finalAnswer,
        ]),
      );
      expect(emitted.last.content, '继续基于当前上下文给出结果');
      expect(
          (await turnRepository.getTurn(50))!.status, ChatTurnStatus.completed);
    });

    test('stops turn with max_tool_calls_reached before planner continues',
        () async {
      final eventRepository = _InMemoryChatEventRepository();
      final turnRepository = _InMemoryChatTurnRepository();
      await turnRepository.createTurn(
        ChatTurn(
          id: 51,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '继续搜',
          toolCallCount: 3,
        ),
      );
      final turn = (await turnRepository.getTurn(51))!;

      final harness = TurnHarness(
        plannerService: _NativeDecisionPlannerService(const []),
        turnRepository: turnRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: _AlwaysStopVerifier(),
        toolCallService: _FakeToolCallService(
          executeResult: const ToolPreparationResult.noTool(),
        ),
        limits: const AgentLoopLimits(maxToolCallsPerTurn: 3),
        chatStorage: _NoopChatStorage(),
      );

      final emitted = await harness
          .runTurn(
            turn: turn,
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      expect(
        emitted.map((event) => event.eventType),
        [ChatEventType.userMessage, ChatEventType.turnStatus],
      );
      expect(emitted.last.content, 'max_tool_calls_reached');
      expect((await turnRepository.getTurn(51))!.status, ChatTurnStatus.failed);
      expect(
        (await turnRepository.getTurn(51))!.errorMessage,
        'max_tool_calls_reached',
      );
    });

    test('stops turn with max_duration_reached before planner continues',
        () async {
      final eventRepository = _InMemoryChatEventRepository();
      final turnRepository = _InMemoryChatTurnRepository();
      await turnRepository.createTurn(
        ChatTurn(
          id: 52,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '继续搜',
          createdAt: DateTime.now().subtract(const Duration(minutes: 10)),
          updatedAt: DateTime.now().subtract(const Duration(minutes: 10)),
        ),
      );
      final turn = (await turnRepository.getTurn(52))!;

      final harness = TurnHarness(
        plannerService: _NativeDecisionPlannerService(const []),
        turnRepository: turnRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: _AlwaysStopVerifier(),
        toolCallService: _FakeToolCallService(
          executeResult: const ToolPreparationResult.noTool(),
        ),
        limits: const AgentLoopLimits(maxDuration: Duration(minutes: 1)),
        chatStorage: _NoopChatStorage(),
      );

      final emitted = await harness
          .runTurn(
            turn: turn,
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      expect(
        emitted.map((event) => event.eventType),
        [ChatEventType.userMessage, ChatEventType.turnStatus],
      );
      expect(emitted.last.content, 'max_duration_reached');
      expect((await turnRepository.getTurn(52))!.status, ChatTurnStatus.failed);
      expect(
        (await turnRepository.getTurn(52))!.errorMessage,
        'max_duration_reached',
      );
    });

    test('active time limit closes a stalled planner request', () async {
      final events = _InMemoryChatEventRepository();
      final turns = _InMemoryChatTurnRepository();
      final turnId = await turns.createTurn(ChatTurn(
        groupId: 1,
        status: ChatTurnStatus.running,
        userInput: '继续搜',
      ));
      final turn = (await turns.getTurn(turnId))!;
      final response = Completer<void>();
      addTearDown(() {
        if (!response.isCompleted) response.complete();
      });
      PlannerRequest? request;
      final llm = _QueuedNativeDecisionLLM(const [
        ModelTurnDecision(
          toolCalls: [],
          assistantMessage: 'Late answer',
          providerState: {},
          isTerminal: true,
        ),
      ]);
      final harness = TurnHarness(
        plannerService: AgentPlannerService(llm: llm),
        turnRepository: turns,
        eventRepository: events,
        transcriptBuilderService:
            TranscriptBuilderService(eventRepository: events),
        turnVerifier: _AlwaysStopVerifier(),
        toolCallService: _FakeToolCallService(
          executeResult: const ToolPreparationResult.noTool(),
        ),
        limits: const AgentLoopLimits(
          maxActiveDuration: Duration(milliseconds: 180),
        ),
        chatStorage: _NoopChatStorage(),
      );
      final run = AgentRunManager().start(
        groupId: 1,
        execute: (run) async {
          run.bindTurn(turnId);
          llm.onNextRequest = () {
            request = run.plannerRequest;
            return response.future;
          };
          await harness
              .runTurn(
                  turn: turn, config: ChatConfig(systemPrompt: '', run: run))
              .drain<void>();
          return AgentRunOutcome.completed;
        },
      )!;

      expect(await run.done, AgentRunOutcome.completed);
      expect(request?.isCancellationRequested, true);
      expect(
          (await turns.getTurn(turnId))!.errorMessage, 'max_duration_reached');
      response.complete();
      final transcript = await events.listEventsByTurn(turnId);
      expect(transcript.last.content, 'max_duration_reached');
      expect(
          transcript
              .where((event) => event.eventType == ChatEventType.finalAnswer),
          isEmpty);
    });

    group('partial decisions', () {
      late _InMemoryChatEventRepository events;
      late _InMemoryChatTurnRepository turns;
      late _InMemoryChatTurnStepRepository steps;
      late ChatTurn turn;
      final config = ChatConfig(systemPrompt: '');

      setUp(() async {
        events = _InMemoryChatEventRepository();
        turns = _InMemoryChatTurnRepository();
        steps = _InMemoryChatTurnStepRepository();
        turn = ChatTurn(
          id: 51,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '准备行程，确认安排后再分享。',
        );
        await turns.createTurn(turn);
      });

      TurnHarness harnessFor(
        List<String> tools,
        List<ToolPreparationResult> results,
      ) =>
          TurnHarness(
            plannerService: _NativeDecisionPlannerService([
              ModelTurnDecision(
                toolCalls: [
                  for (var i = 0; i < tools.length; i++)
                    ModelToolCall(
                      toolName: tools[i],
                      providerCallId: 'id_$i',
                      arguments: const {},
                      sequence: i + 1,
                    ),
                ],
                assistantMessage: null,
                providerState: const {'response_id': 'r1'},
                isTerminal: false,
              ),
              const ModelTurnDecision(
                toolCalls: [],
                assistantMessage: '这里是当前进度。',
                providerState: {'response_id': 'r2'},
                isTerminal: true,
              ),
            ]),
            turnRepository: turns,
            turnStepRepository: steps,
            eventRepository: events,
            transcriptBuilderService: TranscriptBuilderService(
              eventRepository: events,
            ),
            turnVerifier: TurnVerifier(),
            toolCallService: _SequencedToolCallService(results),
            chatStorage: _NoopChatStorage(),
          );

      const written = ToolPreparationResult(
        toolResult: ToolResult(
          toolName: 'Write',
          status: ToolExecutionStatus.success,
          data: {'filePath': '/workspaces/.default/plan.md'},
        ),
      );

      group('repeated tool failure limit', () {
        const failingTool = 'prepare_example';
        const independentTool = 'read_example';
        const names = {failingTool, independentTool};
        const skipReason = 'tool_failure_limit_reached';
        const unusedAnswer = ModelTurnDecision(
          toolCalls: [],
          assistantMessage: '已整理已有结果。',
          providerState: {},
          isTerminal: true,
        );
        late _QueuedNativeDecisionLLM llm;
        late FollowUpDispatchQueue followUps;
        late List<(String, String)> executed;

        setUp(() {
          llm = _QueuedNativeDecisionLLM([]);
          followUps = FollowUpDispatchQueue();
          executed = [];
        });

        Future<TurnHarness> harness({SessionContextService? context}) async {
          final registry = ToolRuntimeRegistry(
            handlers: [
              for (final name in names)
                _FixtureToolHandler(name, (context) {
                  final input = context.arguments['input'] as String;
                  executed.add((name, input));
                  final failed =
                      name == failingTool && !input.startsWith('valid-');
                  return ToolResult(
                    toolName: name,
                    status: failed
                        ? ToolExecutionStatus.failure
                        : ToolExecutionStatus.success,
                    errorMessage: failed ? 'invalid_example_input' : null,
                    data: {'input': input},
                  );
                }),
            ],
          );
          final storage = _NoopChatStorage();
          final policy = await _createToolPolicyService();
          return TurnHarness(
            plannerService: AgentPlannerService(
              llm: llm,
              toolPolicyService: policy,
              availableTools: registry.getAllDefinitions(),
            ),
            turnRepository: turns,
            turnStepRepository: steps,
            eventRepository: events,
            transcriptBuilderService: TranscriptBuilderService(
              eventRepository: events,
            ),
            turnVerifier: TurnVerifier(),
            toolCallService: ToolCallService(
              runtimeRegistry: registry,
              toolExecutor: ToolExecutor(chatStorage: storage),
              toolPolicyService: policy,
            ),
            followUpDispatchQueue: followUps,
            sessionContextService: context,
            chatStorage: storage,
          );
        }

        ModelTurnDecision batch(List<(String, String)> proposals) {
          final calls = [
            for (final (index, (name, id)) in proposals.indexed)
              ModelToolCall(
                toolName: name,
                providerCallId: id,
                arguments: {'input': id},
                sequence: index,
              ),
          ];
          return ModelTurnDecision(
            toolCalls: calls,
            providerStyle: ChatTurnProviderStyle.openaiChatCompletions,
            assistantMessage: null,
            providerState: {
              'raw_assistant_message': {
                'role': 'assistant',
                'tool_calls': [
                  for (final call in calls)
                    {
                      'id': call.providerCallId,
                      'type': 'function',
                      'function': {
                        'name': call.toolName,
                        'arguments': jsonEncode(call.arguments),
                      },
                    },
                ],
              },
            },
            isTerminal: false,
          );
        }

        test(
          'pauses one tool after three failed decisions and pairs stale calls before failing',
          () async {
            llm.decisions.addAll([
              batch([(failingTool, 'first')]),
              batch([(independentTool, 'read-one')]),
              batch([(failingTool, 'second')]),
              batch([(independentTool, 'read-two')]),
              batch([(failingTool, 'third')]),
              batch([
                (failingTool, 'blocked-mixed'),
                (independentTool, 'read-three'),
              ]),
              batch([(failingTool, 'blocked-repair')]),
              batch([(failingTool, 'blocked-stop')]),
              unusedAnswer,
            ]);

            final emitted = await (await harness())
                .runTurn(turn: turn, config: config)
                .toList();
            expect(executed, [
              (failingTool, 'first'),
              (independentTool, 'read-one'),
              (failingTool, 'second'),
              (independentTool, 'read-two'),
              (failingTool, 'third'),
              (independentTool, 'read-three'),
            ]);
            expect(llm.offeredTools, [
              for (var round = 0; round < 5; round++) names,
              for (var round = 0; round < 3; round++) {independentTool},
            ]);
            expect(llm.decisions.single, unusedAnswer);
            final skipped = emitted
                .where(
                  (e) =>
                      e.eventType == ChatEventType.toolError &&
                      e.payloadJson?['errorMessage'] == 'tool_not_executed',
                )
                .toList();
            expect(skipped.map((e) => e.payloadJson?['providerCallId']), [
              'blocked-mixed',
              'blocked-repair',
              'blocked-stop',
            ]);
            expect(
              skipped.map((e) => e.payloadJson?['data']['reason']),
              everyElement(skipReason),
            );
            expect(
              llm.lastCarriers
                  .whereType<SyntheticCarrier>()
                  .where(
                    (carrier) =>
                        carrier.role == SyntheticRole.toolResult &&
                        carrier.content.contains(skipReason),
                  )
                  .map((c) => c.toolCallId),
              ['blocked-mixed', 'blocked-repair'],
            );

            final ledger = await steps.listSteps(turn.id!);
            expect(
              ledger
                  .where((step) => step.status == ChatTurnStepStatus.skipped)
                  .map((step) => step.providerCallId),
              ['blocked-mixed', 'blocked-repair', 'blocked-stop'],
            );
            final result = (await turns.getTurn(turn.id!))!;
            expect(result.status, ChatTurnStatus.failed);
            expect(result.errorMessage, 'planner_tool_failure_limit_reached');
            expect(result.toolCallCount, 6);
            expect(emitted.last.isFailedAnswer, isTrue);
          },
        );

        test(
          'counts one outcome per tool and decision and clears on its own success',
          () async {
            llm.decisions.addAll([
              batch([
                (failingTool, 'same-round-one'),
                (failingTool, 'same-round-two'),
                (failingTool, 'same-round-three'),
              ]),
              batch([(failingTool, 'second-round')]),
              batch([(failingTool, 'valid-reset')]),
              batch([(failingTool, 'after-reset-one')]),
              batch([(failingTool, 'after-reset-two')]),
              batch([(failingTool, 'valid-again')]),
              unusedAnswer,
            ]);

            final emitted = await (await harness())
                .runTurn(turn: turn, config: config)
                .toList();
            expect(
              executed.map((call) => call.$2).toList(),
              unorderedEquals([
                'same-round-one',
                'same-round-two',
                'same-round-three',
                'second-round',
                'valid-reset',
                'after-reset-one',
                'after-reset-two',
                'valid-again',
              ]),
            );
            expect(llm.offeredTools, everyElement(names));
            expect(
              emitted.where(
                (event) =>
                    event.payloadJson?['errorMessage'] == 'tool_not_executed',
              ),
              isEmpty,
            );
            expect(
              (await turns.getTurn(turn.id!))!.status,
              ChatTurnStatus.completed,
            );
          },
        );

        test(
          'an accepted user follow-up allows the paused tool in the new request',
          () async {
            llm.decisions.addAll([
              batch([(failingTool, 'first')]),
              batch([(failingTool, 'second')]),
              batch([(failingTool, 'third')]),
              batch([(failingTool, 'before-followup')]),
              batch([(failingTool, 'valid-after-followup')]),
              unusedAnswer,
            ]);
            final current = await harness();
            await for (final event in current.runTurn(
              turn: turn,
              config: config,
            )) {
              if (event.eventType == ChatEventType.toolError &&
                  event.payloadJson?['providerCallId'] == 'before-followup' &&
                  event.payloadJson?['errorMessage'] == 'tool_not_executed') {
                followUps.enqueue(
                  groupId: turn.groupId,
                  request: const SendMessageRequest(text: '请改用新的输入'),
                );
              }
            }
            expect(executed, [
              (failingTool, 'first'),
              (failingTool, 'second'),
              (failingTool, 'third'),
              (failingTool, 'valid-after-followup'),
            ]);
            expect(llm.offeredTools, [
              names,
              names,
              names,
              {independentTool},
              names,
              names,
            ]);
            expect(
              llm.lastCarriers.whereType<SyntheticCarrier>().any(
                (carrier) => carrier.content == '请改用新的输入',
              ),
              isTrue,
            );
            expect(
              (await turns.getTurn(turn.id!))!.status,
              ChatTurnStatus.completed,
            );
          },
        );

        test(
          'keeps failed rounds through compaction and the next provider reply',
          () async {
            llm.decisions.addAll([
              batch([(failingTool, 'before-one')]),
              batch([(failingTool, 'before-two')]),
              batch([(independentTool, 'lookup-before-compaction')]),
              batch([(failingTool, 'after-compaction')]),
              batch([(failingTool, 'blocked-after-compaction')]),
              unusedAnswer,
            ]);

            final current = await harness(context: _CompactAfterLookup());
            final emitted = await current
                .runTurn(turn: turn, config: config)
                .toList();
            expect(
              (await turns.getTurn(turn.id!))!.stopReason,
              'auto_compacted_continue',
            );
            final continuation = turns.turns.values.singleWhere(
              (entry) => entry.id != turn.id,
            );
            expect(
              continuation.finalResponseText,
              unusedAnswer.assistantMessage,
            );
            expect(executed, [
              (failingTool, 'before-one'),
              (failingTool, 'before-two'),
              (independentTool, 'lookup-before-compaction'),
              (failingTool, 'after-compaction'),
            ]);
            expect(llm.offeredTools, [
              names,
              names,
              names,
              names,
              {independentTool},
              {independentTool},
            ]);
            final skipped = emitted.singleWhere(
              (event) =>
                  event.payloadJson?['errorMessage'] == 'tool_not_executed',
            );
            expect(skipped.turnId, continuation.id);
            expect(
              skipped.payloadJson?['providerCallId'],
              'blocked-after-compaction',
            );
            expect(skipped.payloadJson?['data']['reason'], skipReason);
          },
        );
      });

      group('web lookup budget', () {
        final storage = _NoopChatStorage();
        late _QueuedNativeDecisionLLM llm;
        late ToolCallService tools;
        late ToolPolicyService policy;
        late List<String> executed;
        late FollowUpDispatchQueue followUps;
        const names = {'web_search', 'fetch_webpage', 'create_reminder'};
        const answer = ModelTurnDecision(
          toolCalls: [],
          assistantMessage: '查到的线路可以通行。',
          providerState: {},
          isTerminal: true,
        );

        setUp(() async {
          llm = _QueuedNativeDecisionLLM([]);
          policy = await _createToolPolicyService();
          executed = [];
          followUps = FollowUpDispatchQueue();
          tools = ToolCallService(
            toolPolicyService: policy,
            toolExecutor: ToolExecutor(
              chatStorage: storage,
              webSearcher: (
                  {required query, maxResults, includeImages = false}) async {
                executed.add(query);
                return ToolResult(
                  toolName: 'web_search',
                  status: ToolExecutionStatus.success,
                  data: {
                    'query': query,
                    'results': [
                      {'url': 'https://example.org/route', 'snippet': '线路通行'}
                    ],
                  },
                );
              },
              webpageFetcher: (
                  {required groupId,
                  required url,
                  required prompt,
                  sideRuntimeConfigOverride}) async {
                executed.add(url);
                return ToolResult(
                  toolName: 'fetch_webpage',
                  status: ToolExecutionStatus.success,
                  data: {'url': url, 'processedContent': '道路已开放'},
                );
              },
              reminderCreator: ({required title, dueAt, note}) async {
                executed.add(title);
                return const ToolResult(
                  toolName: 'create_reminder',
                  status: ToolExecutionStatus.success,
                  data: {'reminderId': 'created'},
                );
              },
            ),
          );
        });

        TurnHarness harness({
          AgentLoopLimits limits = const AgentLoopLimits(maxWebLookupRounds: 1),
          SessionContextService? context,
        }) =>
            TurnHarness(
              plannerService: AgentPlannerService(
                llm: llm,
                toolPolicyService: policy,
                availableTools: [
                  for (final name in names) tools.findDefinition(name)!
                ],
              ),
              turnRepository: turns,
              turnStepRepository: steps,
              eventRepository: events,
              transcriptBuilderService:
                  TranscriptBuilderService(eventRepository: events),
              turnVerifier: TurnVerifier(),
              toolCallService: tools,
              limits: limits,
              followUpDispatchQueue: followUps,
              sessionContextService: context ??
                  SessionContextService(
                    chatTurnRepository: turns,
                    chatEventRepository: events,
                    snapshotRepository:
                        SessionContextSnapshotRepository(storage),
                    chatStorage: storage,
                    contextProjector: SessionContextProjector(),
                    tokenBudgetService: _testTokenBudgetService(
                      maxContextTokens: 50000,
                      reservedOutputTokens: 1000,
                      safetyMarginTokens: 500,
                    ),
                    summaryService: SessionSummaryService(
                      summaryGenerator: (_) async => 'summary',
                    ),
                    chatService: ChatService(llm: llm),
                  ),
              chatStorage: storage,
            );

        ModelTurnDecision batch(List<(String, String)> items,
            {bool extended = false, String? preamble}) {
          final calls = [
            for (final (index, (id, name)) in items.indexed)
              ModelToolCall(
                providerCallId: id,
                toolName: name,
                sequence: index,
                arguments: {
                  if (name == 'web_search') 'query': id,
                  if (name == 'fetch_webpage') ...{
                    'url': 'https://example.org/$id',
                    'prompt': '核实路况',
                  },
                  if (name == 'create_reminder') ...{
                    'title': '出发',
                    'dueAt': '2030-08-01T10:00:00',
                  },
                  if (extended) 'extendedResearch': true,
                },
              ),
          ];
          return ModelTurnDecision(
            toolCalls: calls,
            providerStyle: ChatTurnProviderStyle.openaiChatCompletions,
            assistantMessage: preamble,
            providerState: {
              'raw_assistant_message': {
                'role': 'assistant',
                if (preamble != null) 'content': preamble,
                'tool_calls': [
                  for (final call in calls)
                    {
                      'id': call.providerCallId,
                      'type': 'function',
                      'function': {
                        'name': call.toolName,
                        'arguments': jsonEncode(call.arguments),
                      },
                    }
                ],
              },
            },
            isTerminal: false,
          );
        }

        List<SyntheticCarrier> replay() => llm.lastCarriers
            .whereType<SyntheticCarrier>()
            .where((c) => c.role == SyntheticRole.toolResult)
            .toList();

        test('pairs every refused call and answers from the original evidence',
            () async {
          llm.decisions.addAll([
            batch([('main', 'web_search'), ('route', 'fetch_webpage')]),
            batch([('extra', 'web_search'), ('other', 'fetch_webpage')],
                extended: true),
            answer,
          ]);
          final emitted =
              await harness().runTurn(turn: turn, config: config).toList();
          expect(
              executed, unorderedEquals(['main', 'https://example.org/route']));
          expect(llm.offeredTools, [
            names,
            {'create_reminder'},
            {'create_reminder'}
          ]);
          expect(
              llm.lastCarriers.whereType<RawAssistantCarrier>(), hasLength(2));
          final results = replay();
          expect(results.map((r) => r.toolCallId),
              unorderedEquals(['main', 'route', 'extra', 'other']));
          expect(results.singleWhere((r) => r.toolCallId == 'main').content,
              contains('线路通行'));
          expect(results.singleWhere((r) => r.toolCallId == 'route').content,
              contains('道路已开放'));
          for (final id in ['extra', 'other']) {
            expect(results.singleWhere((r) => r.toolCallId == id).content,
                contains('web_lookup_budget_exhausted'));
          }
          final ledger = await steps.listSteps(turn.id!);
          expect(ledger.map((s) => s.status), [
            ChatTurnStepStatus.completed,
            ChatTurnStepStatus.completed,
            ChatTurnStepStatus.skipped,
            ChatTurnStepStatus.skipped,
          ]);
          expect(
              emitted.where(
                  (e) => e.eventType == ChatEventType.toolExecutionStarted),
              hasLength(2));
          expect(
              emitted
                  .singleWhere((e) => e.eventType == ChatEventType.finalAnswer)
                  .content,
              answer.assistantMessage);
          final completed = (await turns.getTurn(turn.id!))!;
          expect(completed.status, ChatTurnStatus.completed);
          expect(completed.toolCallCount, 2);
        });

        test('fails on a second refused decision after closing both snapshots',
            () async {
          const preamble = '我会再查一页。';
          llm.decisions.addAll([
            batch([('main', 'web_search')]),
            batch([('extra', 'web_search')]),
            batch([('retry', 'fetch_webpage')], preamble: preamble),
            answer,
          ]);
          final emitted =
              await harness().runTurn(turn: turn, config: config).toList();
          expect(executed, ['main']);
          expect(llm.decisions.single, answer);
          expect(replay().last.content, contains('web_lookup_budget_exhausted'));
          final skipped =
              emitted.where((e) => e.eventType == ChatEventType.toolError);
          expect(skipped.map((e) => e.payloadJson?['providerCallId']),
              ['extra', 'retry']);
          expect(skipped.map((e) => e.payloadJson?['data']['reason']),
              everyElement('web_lookup_budget_exhausted'));
          final ledger = await steps.listSteps(turn.id!);
          expect(ledger.map((s) => s.status), [
            ChatTurnStepStatus.completed,
            ChatTurnStepStatus.skipped,
            ChatTurnStepStatus.skipped,
          ]);
          final failed = (await turns.getTurn(turn.id!))!;
          expect(failed.status, ChatTurnStatus.failed);
          expect(failed.errorMessage, 'planner_unsupported_tool');
          expect(failed.toolCallCount, 1);
          expect(emitted.last.isFailedAnswer, isTrue);
          expect(emitted.last.content, isNot(preamble));
        });

        test(
            'keeps an independent confirmation and its deferred skipped sibling',
            () async {
          turn =
              turn.copyWith(userInput: '查一下路况，再设一个 2030 年 8 月 1 日上午十点出发的提醒。');
          await turns.createTurn(turn);
          llm.decisions.addAll([
            batch([('main', 'web_search')]),
            batch([('remind', 'create_reminder'), ('other', 'fetch_webpage')]),
            // The reminder made progress. Only this next decision was
            // entirely refused, so it still gets one chance to answer.
            batch([('retry', 'web_search')]),
            answer,
          ]);
          final initial =
              await harness().runTurn(turn: turn, config: config).toList();
          expect(
              initial.last.eventType, ChatEventType.assistantToolConfirmation);
          expect(initial.where((e) => e.eventType == ChatEventType.toolError),
              isEmpty);
          expect(executed, ['main']);
          final pending = ToolInvocation.fromJson(initial.last.payloadJson!);
          final resumed = await harness()
              .resumeAfterConfirmation(
                turnId: turn.id!,
                invocation: pending,
                config: config,
              )
              .toList();
          expect(executed, ['main', '出发']);
          expect(llm.offeredTools.last, {'create_reminder'});
          final results = replay();
          expect(results.map((r) => r.toolCallId),
              ['main', 'remind', 'other', 'retry']);
          expect(results.skip(2).map((r) => r.content),
              everyElement(contains('web_lookup_budget_exhausted')));
          expect(resumed.last.content, answer.assistantMessage);
          expect((await turns.getTurn(turn.id!))!.status,
              ChatTurnStatus.completed);
        });

        for (final (extended, allowance) in [(false, 2), (true, 12)]) {
          test(
              'admits $allowance default rounds with parallel reads (extended: $extended)',
              () async {
            turn = turn.copyWith(
                userInput: extended ? '深入调查沿途路况，广泛核对各地通报。' : '查一下路况。');
            await turns.createTurn(turn);
            llm.decisions.addAll([
              for (var i = 0; i < allowance; i++)
                batch(
                    [('search-$i', 'web_search'), ('page-$i', 'fetch_webpage')],
                    extended: extended && i == 0),
              answer,
            ]);
            await harness(limits: const AgentLoopLimits())
                .runTurn(turn: turn, config: config)
                .drain<void>();
            expect(executed, hasLength(allowance * 2));
            expect(llm.offeredTools, [
              for (var i = 0; i < allowance; i++) names,
              {'create_reminder'},
            ]);
          });
        }

        test('a consumed follow-up can request new evidence', () async {
          llm.decisions.addAll([
            batch([('first', 'web_search')]),
            batch([('second', 'web_search')]),
            answer,
          ]);
          await for (final event
              in harness().runTurn(turn: turn, config: config)) {
            if (event.eventType == ChatEventType.toolResult &&
                event.payloadJson?['providerCallId'] == 'first') {
              followUps.enqueue(
                groupId: turn.groupId,
                request: const SendMessageRequest(text: '也查一下返程路况'),
              );
            }
          }
          expect(executed, ['first', 'second']);
          expect(llm.offeredTools, [
            names,
            names,
            {'create_reminder'}
          ]);
        });

        test('compaction and a fresh provider reply preserve spent rounds',
            () async {
          llm.decisions.addAll([
            batch([('main', 'web_search')]),
            batch([('extra', 'web_search')]),
            answer,
          ]);
          await harness(context: _CompactAfterLookup())
              .runTurn(turn: turn, config: config)
              .drain<void>();
          expect((await turns.getTurn(turn.id!))!.stopReason,
              'auto_compacted_continue');
          final continuation =
              turns.turns.values.singleWhere((t) => t.id != turn.id);
          expect(continuation.finalResponseText, answer.assistantMessage);
          expect(executed, ['main']);
          expect(llm.offeredTools, [
            names,
            {'create_reminder'},
            {'create_reminder'}
          ]);
          expect(
              replay().single.content, contains('web_lookup_budget_exhausted'));
        });
      });

      group('filtered provider calls', () {
        late _QueuedNativeDecisionLLM llm;
        late Map<String, dynamic> snapshot;
        late FollowUpDispatchQueue followUps;
        Future<TurnHarness> setupPlanner(
          List<(String?, String)> calls,
          List<ToolPreparationResult> results, {
          String? preamble,
          AgentLoopLimits limits = const AgentLoopLimits(),
          RuntimeNowProvider? clock,
        }) async {
          followUps = FollowUpDispatchQueue();
          snapshot = {
            'role': 'assistant',
            if (preamble != null) 'content': preamble,
            'tool_calls': [
              for (final (id, name) in calls)
                {
                  if (id != null) 'id': id,
                  'type': 'function',
                  'function': {'name': name, 'arguments': '{}'},
                }
            ],
          };
          llm = _QueuedNativeDecisionLLM([
            ModelTurnDecision(
              toolCalls: [
                for (final (index, (id, name)) in calls.indexed)
                  ModelToolCall(
                    providerCallId: id,
                    toolName: name,
                    sequence: index,
                    arguments: const {},
                  ),
              ],
              providerStyle: ChatTurnProviderStyle.openaiChatCompletions,
              assistantMessage: preamble,
              providerState: {
                'response_id': 'provider-batch',
                'raw_assistant_message': snapshot,
              },
              isTerminal: false,
            ),
            const ModelTurnDecision(
              toolCalls: [],
              assistantMessage: '已核对执行结果。',
              providerState: {},
              isTerminal: true,
            ),
          ]);
          final storage = _NoopChatStorage();
          return TurnHarness(
            plannerService: AgentPlannerService(
              llm: llm,
              toolPolicyService: await _createToolPolicyService(),
              availableTools: const [
                ToolDefinition(name: 'Write'),
                ToolDefinition(name: 'create_reminder'),
              ],
            ),
            turnRepository: turns,
            turnStepRepository: steps,
            eventRepository: events,
            transcriptBuilderService:
                TranscriptBuilderService(eventRepository: events),
            turnVerifier: TurnVerifier(),
            toolCallService: _SequencedToolCallService(results),
            limits: limits,
            followUpDispatchQueue: followUps,
            chatStorage: storage,
            sessionContextService: SessionContextService(
              chatTurnRepository: turns,
              chatEventRepository: events,
              snapshotRepository: SessionContextSnapshotRepository(storage),
              chatStorage: storage,
              contextProjector: SessionContextProjector(),
              tokenBudgetService: _testTokenBudgetService(
                maxContextTokens: 10000,
                reservedOutputTokens: 1000,
                safetyMarginTokens: 500,
              ),
              summaryService: SessionSummaryService(
                summaryGenerator: (_) async => 'summary',
              ),
              chatService: ChatService(llm: llm),
              runtimeUserContextService:
                  RuntimeUserContextService(nowProvider: clock),
            ),
          );
        }

        List<SyntheticCarrier> replay() {
          final carriers = llm.lastCarriers;
          expect(carriers.whereType<RawAssistantCarrier>().single.rawJson,
              snapshot);
          return carriers
              .whereType<SyntheticCarrier>()
              .where((c) => c.role == SyntheticRole.toolResult)
              .toList();
        }

        test('a steer during preparation only replays dispatched clock samples',
            () async {
          var sampleCount = 0;
          final harness = await setupPlanner(
            [('save', 'Write')],
            [written],
            clock: () {
              final sampled = DateTime.utc(2027, 1, 1, 0, 0, sampleCount++);
              if (sampleCount == 2) {
                followUps.enqueue(
                  groupId: turn.groupId,
                  request: const SendMessageRequest(
                    text: 'Include the filename.',
                    dispatchMode: SendMessageDispatchMode.steer,
                  ),
                );
              }
              return sampled;
            },
          );
          final run = AgentRunManager().start(
            groupId: turn.groupId,
            execute: (run) async {
              run.bindTurn(turn.id!);
              await harness
                  .runTurn(
                    turn: turn,
                    config: ChatConfig(systemPrompt: '', run: run),
                  )
                  .drain<void>();
              return AgentRunOutcome.completed;
            },
          )!;

          expect(await run.done, AgentRunOutcome.completed);
          expect(sampleCount, 3);
          final carriers = llm.lastCarriers.whereType<SyntheticCarrier>();
          expect(
            carriers
                .where((carrier) =>
                    carrier.content.contains('# planningClockSample'))
                .map((carrier) => carrier.content),
            [
              contains('2027-01-01T00:00:00+00:00'),
              contains('2027-01-01T00:00:02+00:00'),
            ],
          );
          final nativeReceipt = replay().single;
          expect(
            carriers
                .skipWhile((carrier) => carrier != nativeReceipt)
                .skip(1)
                .map((carrier) => carrier.content),
            ['Include the filename.', contains('2027-01-01T00:00:02+00:00')],
          );
          expect((await turns.getTurn(turn.id!))?.status,
              ChatTurnStatus.completed);
        });

        test('a steer while planning closes the old batch before replanning',
            () async {
          final harness = await setupPlanner(
            [
              ('missing', 'unknown'),
              ('save', 'Write'),
              ('duplicate', 'Write'),
              ('remind', 'create_reminder'),
            ],
            [],
            preamble: '先记录安排。',
            limits: const AgentLoopLimits(
              maxToolCallsPerTurn: 1,
              maxConsecutiveFailures: 1,
            ),
          );
          final started = Completer<void>();
          final reply = Completer<void>();
          llm.onNextRequest = () {
            started.complete();
            return reply.future;
          };
          final run = harness.runTurn(turn: turn, config: config).toList();
          await started.future;
          followUps.enqueue(
            groupId: turn.groupId,
            request: const SendMessageRequest(text: '先只列计划。'),
          );
          final pending = followUps.entriesForGroup(turn.groupId).single;
          expect(pending.stage, FollowUpStage.waiting);
          reply.complete();
          final emitted = await run;
          expect(pending.stage, FollowUpStage.included);
          final results = replay();
          const ids = ['missing', 'save', 'duplicate', 'remind'];
          expect(results.map((c) => c.toolCallId), ids);
          final fallback = harness
              .debugFallbackPlannerCarriersForTest(emitted)
              .whereType<SyntheticCarrier>();
          expect(
            fallback.where((c) => c.role == SyntheticRole.user).map((c) => c.content),
            [turn.userInput, '先只列计划。'],
          );
          expect(
            fallback.where((c) => c.role == SyntheticRole.toolResult).map((c) => c.toolCallId),
            ids,
          );
          expect(results.first.content, contains('unsupported_tool'));
          expect(results[1].content, contains('pending_user_input'));
          expect(results[2].content, contains('duplicate_tool_call'));
          expect(results.last.content, contains('pending_user_input'));
          final carriers = llm.lastCarriers.whereType<SyntheticCarrier>();
          final input = carriers.singleWhere((c) => c.content == '先只列计划。');
          expect(input.role, SyntheticRole.user);
          expect(llm.lastCarriers.indexOf(input),
              greaterThan(llm.lastCarriers.indexOf(results.last)));
          final preamble = emitted.singleWhere(
              (e) => e.eventType == ChatEventType.assistantPlannerMessage);
          expect(preamble.content, '先记录安排。');
          expect(preamble.payloadJson?['logicalId'], 'toolText:provider-batch');
          final ledger = await steps.listSteps(turn.id!);
          expect(ledger.map((s) => s.providerCallId), ids);
          expect(ledger.map((s) => s.status),
              everyElement(ChatTurnStepStatus.skipped));
          expect(ledger.map((s) => s.providerResponseId),
              everyElement('provider-batch'));
          expect(emitted.last.eventType, ChatEventType.finalAnswer);
          final completed = (await turns.getTurn(turn.id!))!;
          expect(completed.status, ChatTurnStatus.completed);
          expect(completed.iterationCount, 1);
          expect(completed.toolCallCount, 0);
        });

        for (final exhausted in [false, true]) {
          test(
              'a steer after one action closes unstarted calls before '
              'replanning (exhausted: $exhausted)', () async {
            final harness = await setupPlanner(
              [
                ('save', 'Write'),
                ('filtered', 'unknown'),
                ('remind', 'create_reminder'),
                ('duplicate', 'Write'),
              ],
              [written],
              limits: AgentLoopLimits(maxIterations: exhausted ? 1 : 2),
            );
            final emitted = <ChatEvent>[];
            await for (final event
                in harness.runTurn(turn: turn, config: config)) {
              emitted.add(event);
              if (event.eventType != ChatEventType.toolResult) continue;
              followUps.enqueue(
                groupId: turn.groupId,
                request: const SendMessageRequest(
                    text: '下轮另问', dispatchMode: SendMessageDispatchMode.queue),
              );
              followUps.enqueue(
                groupId: turn.groupId,
                request: const SendMessageRequest(text: '不要设置提醒'),
              );
            }
            final entries = followUps.entriesForGroup(turn.groupId);
            expect(entries.first.stage, FollowUpStage.queued);
            final ledger = await steps.listSteps(turn.id!);
            const ids = ['save', 'filtered', 'remind', 'duplicate'];
            expect(ledger.map((step) => step.providerCallId), ids);
            expect(ledger.first.status, ChatTurnStepStatus.completed);
            expect(ledger.skip(1).map((step) => step.status),
                everyElement(ChatTurnStepStatus.skipped));
            expect(ledger.skip(1).map((step) => step.resultJson?['reason']), [
              'unsupported_tool',
              'pending_user_input',
              'duplicate_tool_call'
            ]);
            expect((await turns.getTurn(turn.id!))!.toolCallCount, 1);
            if (exhausted) {
              expect(emitted.last.content, 'max_iterations_reached');
              expect(entries.last.stage, FollowUpStage.waiting);
              expect(
                  followUps
                      .takeNextTurn(turn.groupId)
                      .map((e) => e.request.text),
                  ['下轮另问', '不要设置提醒']);
              expect(llm.decisions, hasLength(1));
              return;
            }
            expect(entries.last.stage, FollowUpStage.included);
            final results = replay();
            expect(results.map((result) => result.toolCallId), ids);
            expect(results.first.content,
                contains('/workspaces/.default/plan.md'));
            expect(results[2].content, contains('pending_user_input'));
            final input = llm.lastCarriers
                .whereType<SyntheticCarrier>()
                .singleWhere((c) => c.content == '不要设置提醒');
            expect(input.role, SyntheticRole.user);
            expect(llm.lastCarriers.indexOf(input),
                greaterThan(llm.lastCarriers.indexOf(results.last)));
            expect(emitted.last.eventType, ChatEventType.finalAnswer);
          });
        }

        test('next-turn, withdrawn and other-group inputs keep the decision',
            () async {
          final harness = await setupPlanner([('save', 'Write')], [written]);
          llm.onNextRequest = () async {
            followUps.enqueue(
              groupId: turn.groupId,
              request: const SendMessageRequest(text: '撤回这条'),
            );
            followUps.withdraw(followUps.entriesForGroup(turn.groupId).single);
            followUps.enqueue(
              groupId: turn.groupId,
              request: const SendMessageRequest(
                text: '另一个话题',
                dispatchMode: SendMessageDispatchMode.queue,
              ),
            );
            followUps.enqueue(
              groupId: turn.groupId + 1,
              request: const SendMessageRequest(text: '别的会话'),
            );
          };
          final emitted =
              await harness.runTurn(turn: turn, config: config).toList();
          expect(replay().single.content,
              contains('/workspaces/.default/plan.md'));
          expect(emitted.where((e) => e.eventType == ChatEventType.userMessage),
              hasLength(1));
          expect(followUps.entriesForGroup(turn.groupId).map((e) => e.stage),
              [FollowUpStage.cancelled, FollowUpStage.queued]);
          expect(followUps.entriesForGroup(turn.groupId + 1).single.stage,
              FollowUpStage.waiting);
        });

        test('no budget to replan leaves the steer for the next turn', () async {
          final harness = await setupPlanner([('save', 'Write')], [],
              limits: const AgentLoopLimits(maxIterations: 1));
          llm.onNextRequest = () async => followUps.enqueue(
                groupId: turn.groupId,
                request: const SendMessageRequest(text: '调整目的地'),
              );
          final emitted =
              await harness.runTurn(turn: turn, config: config).toList();
          expect(emitted.last.content, 'max_iterations_reached');
          expect(emitted.where((e) => e.eventType == ChatEventType.userMessage),
              hasLength(1));
          expect((await steps.listSteps(turn.id!)).single.status,
              ChatTurnStepStatus.skipped);
          expect(llm.decisions, hasLength(1));
          expect(followUps.entriesForGroup(turn.groupId).single.stage,
              FollowUpStage.waiting);
          expect(followUps.takeNextTurn(turn.groupId).single.request.text,
              '调整目的地');
        });

        test('late steering never discards a terminal text answer', () async {
          final harness = await setupPlanner([], []);
          llm.decisions.removeFirst();
          llm.onNextRequest = () async => followUps.enqueue(
                groupId: turn.groupId,
                request: const SendMessageRequest(text: '再对比另一种路线'),
              );
          final emitted =
              await harness.runTurn(turn: turn, config: config).toList();
          expect(emitted.last.eventType, ChatEventType.finalAnswer);
          expect(emitted.last.content, '已核对执行结果。');
          expect(followUps.entriesForGroup(turn.groupId).single.stage,
              FollowUpStage.waiting);
        });

        test('only executes valid calls and pairs filtered ids in order',
            () async {
          final harness = await setupPlanner([
            ('missing', 'unknown'),
            ('save', 'Write'),
            ('duplicate', 'Write'),
          ], [written]);
          await harness.runTurn(turn: turn, config: config).drain<void>();
          final results = replay();
          expect(results.map((c) => c.toolCallId),
              ['missing', 'save', 'duplicate']);
          expect(results.first.content, contains('reason: unsupported_tool'));
          expect(results[1].content, contains('/workspaces/.default/plan.md'));
          expect(results.last.content, contains('reason: duplicate_tool_call'));
          expect((await turns.getTurn(turn.id!))!.toolCallCount, 1);
          final ledger = await steps.listSteps(turn.id!);
          expect(ledger.map((s) => s.status), [
            ChatTurnStepStatus.skipped,
            ChatTurnStepStatus.completed,
            ChatTurnStepStatus.skipped,
          ]);
          expect(ledger.map((s) => s.providerResponseId),
              everyElement('provider-batch'));
        });

        test('does not invent an ID or repeat a retained one', () async {
          final harness = await setupPlanner([
            (null, 'unknown'),
            ('save', 'Write'),
            ('save', 'Write'),
            (null, 'Write'),
          ], [written]);
          await harness.runTurn(turn: turn, config: config).drain<void>();
          expect(replay().single.toolCallId, 'save');
          expect((await steps.listSteps(turn.id!)).single.status,
              ChatTurnStepStatus.completed);
        });

        test('defers filtered and unstarted siblings until confirmation',
            () async {
          final harness = await setupPlanner([
            ('ask', 'create_reminder'),
            ('duplicate', 'create_reminder'),
            ('pending', 'Write'),
            ('missing', 'unknown'),
          ], const [
            ToolPreparationResult(
              toolInvocation: ToolInvocation(
                toolName: 'create_reminder',
                arguments: {},
                status: ToolInvocationStatus.awaitingConfirmation,
                summary: '确认提醒',
                requiresConfirmation: true,
              ),
              toolResult: null,
            ),
            ToolPreparationResult(
              toolResult: ToolResult(
                toolName: 'create_reminder',
                status: ToolExecutionStatus.success,
                data: {'reminderId': 'accepted'},
              ),
            ),
          ]);
          final emitted =
              await harness.runTurn(turn: turn, config: config).toList();
          expect(emitted.last.eventType, ChatEventType.assistantToolConfirmation);
          expect(emitted.where((e) => e.eventType == ChatEventType.toolError),
              isEmpty);
          final pending = ToolInvocation.fromJson(emitted.last.payloadJson!);
          expect(pending.providerCallId, 'ask');
          await harness
              .resumeAfterConfirmation(
                turnId: turn.id!,
                invocation: pending,
                config: config,
              )
              .drain<void>();
          final results = replay();
          expect(results.map((c) => c.toolCallId),
              ['ask', 'duplicate', 'pending', 'missing']);
          expect(results[1].content, contains('duplicate_tool_call'));
          expect(results[2].content, contains('awaiting_confirmation'));
          expect(results[3].content, contains('unsupported_tool'));
          expect((await turns.getTurn(turn.id!))!.toolCallCount, 1);
        });

        test('an entirely unsupported snapshot is still closed', () async {
          final harness = await setupPlanner([('missing', 'unknown')], [],
              preamble: '我先查一下。');
          final emitted =
              await harness.runTurn(turn: turn, config: config).toList();
          expect(
              emitted
                  .singleWhere(
                      (e) => e.eventType == ChatEventType.assistantTurnSnapshot)
                  .payloadJson?['rawAssistantMessage'],
              snapshot);
          final error = emitted
              .singleWhere((e) => e.eventType == ChatEventType.toolError);
          expect(error.payloadJson?['providerCallId'], 'missing');
          expect(error.payloadJson?['errorMessage'], 'tool_not_executed');
          final failed = (await turns.getTurn(turn.id!))!;
          expect(failed.toolCallCount, 0);
          expect(failed.status, ChatTurnStatus.failed);
          expect(failed.errorMessage, 'planner_unsupported_tool');
          expect(emitted.last.eventType, ChatEventType.finalAnswer);
          expect(emitted.last.isFailedAnswer, isTrue);
          expect(emitted.last.content, isNot(snapshot['content']));
        });
      });

      test('keeps successful work and pairs failed and unexecuted calls',
          () async {
        final harness = harnessFor(
          ['Write', 'Edit', 'Delete'],
          [
            written,
            const ToolPreparationResult(
              toolResult: ToolResult(
                toolName: 'Edit',
                status: ToolExecutionStatus.failure,
                errorMessage: 'file_not_found',
              ),
            ),
          ],
        );
        final emitted = await harness.runTurn(turn: turn, config: config).toList();
        final results = emitted.where((event) =>
            event.eventType == ChatEventType.toolResult ||
            event.eventType == ChatEventType.toolError);
        expect(results.map((event) => event.payloadJson?['providerCallId']),
            ['id_0', 'id_1', 'id_2']);
        expect(results.map((event) => event.payloadJson?['stepId']), [1, 2, 3]);
        expect(results.last.payloadJson?['errorMessage'], 'tool_not_executed');
        expect(results.last.payloadJson?['data']['reason'], 'earlier_tool_failed');
        final ledger = await steps.listSteps(turn.id!);
        expect(ledger.map((step) => step.status), [
          ChatTurnStepStatus.completed,
          ChatTurnStepStatus.failed,
          ChatTurnStepStatus.skipped,
        ]);
        expect(ledger.first.resultJson, written.toolResult!.data);
        expect((await turns.getTurn(turn.id!))!.toolCallCount, 2);
        expect(emitted.last.eventType, ChatEventType.finalAnswer);
      });

      for (final action in const [
        ToolResult(
          toolName: 'share_result',
          status: ToolExecutionStatus.success,
          data: {'shareStatus': 'dismissed'},
        ),
        ToolResult(
          toolName: 'create_calendar_event',
          status: ToolExecutionStatus.success,
          data: {'launchStatus': 'launched'},
        ),
      ]) {
        test('returns control after ${action.externalActionOutcome}', () async {
          final harness = harnessFor(
            [action.toolName, 'Delete'],
            [ToolPreparationResult(toolResult: action)],
          );
          final emitted =
              await harness.runTurn(turn: turn, config: config).toList();
          expect(emitted.where((e) => e.eventType == ChatEventType.toolResult).single
              .payloadJson?['data'], action.data);
          expect((await steps.listSteps(turn.id!)).last.status,
              ChatTurnStepStatus.skipped);
          expect((await turns.getTurn(turn.id!))!.toolCallCount, 1);
          expect(emitted.last.eventType, ChatEventType.finalAnswer);
        });
      }

      test('a verified creation can continue to another action', () async {
        final harness = harnessFor(
          ['create_reminder', 'Write'],
          [
            const ToolPreparationResult(
              toolResult: ToolResult(
                toolName: 'create_reminder',
                status: ToolExecutionStatus.success,
                data: {'reminderId': 'accepted'},
              ),
            ),
            written,
          ],
        );
        await harness.runTurn(turn: turn, config: config).drain<void>();
        expect((await turns.getTurn(turn.id!))!.toolCallCount, 2);
        expect((await steps.listSteps(turn.id!)).last.status,
            ChatTurnStepStatus.completed);
      });

      test('closes a pending call before skipped calls and ignores stale confirmation',
          () async {
        final harness = harnessFor(
          ['Write', 'create_reminder', 'share_result'],
          [
            written,
            const ToolPreparationResult(
              toolInvocation: ToolInvocation(
                toolName: 'create_reminder',
                arguments: {},
                status: ToolInvocationStatus.awaitingConfirmation,
                summary: '确认提醒',
                requiresConfirmation: true,
              ),
              toolResult: null,
            ),
            const ToolPreparationResult(
              toolInvocation: ToolInvocation(
                toolName: 'create_reminder',
                arguments: {},
                status: ToolInvocationStatus.running,
                summary: '正在设置',
                requiresConfirmation: false,
              ),
              toolResult: null,
            ),
          ],
        );
        final emitted =
            await harness.runTurn(turn: turn, config: config).toList();
        expect(emitted.last.eventType, ChatEventType.assistantToolConfirmation);
        final invocation = ToolInvocation.fromJson(emitted.last.payloadJson!);
        expect(invocation.providerCallId, 'id_1');
        Future<List<ChatEvent>> resume(ToolInvocation pending) =>
            harness.resumeAfterConfirmation(
              turnId: turn.id!,
              invocation: pending,
              config: config,
            ).toList();

        expect(await resume(invocation.copyWith(stepId: 1)), isEmpty);
        final resumed = await resume(invocation);
        final errors = resumed.where((e) => e.eventType == ChatEventType.toolError);
        expect(errors.map((event) => event.payloadJson?['providerCallId']),
            ['id_1', 'id_2']);
        expect(errors.first.payloadJson?['status'], ToolExecutionStatus.failure.name);
        expect(errors.first.payloadJson?['data']['outcome'], 'unconfirmed');
        expect(errors.last.payloadJson?['errorMessage'], 'tool_not_executed');
        expect(resumed.last.eventType, ChatEventType.finalAnswer);
        expect(await resume(invocation), isEmpty);
        expect((await turns.getTurn(turn.id!))!.toolCallCount, 2);
      });
    });

    test('pauses on a later tool after an earlier tool already succeeded',
        () async {
      final eventRepository = _InMemoryChatEventRepository();
      final turnRepository = _InMemoryChatTurnRepository();
      final turn = ChatTurn(
        id: 6,
        groupId: 1,
        status: ChatTurnStatus.running,
        userInput: '先搜数据库版本，再帮我创建提醒',
      );
      await turnRepository.createTurn(turn);

      final harness = TurnHarness(
        plannerService: _FakePlannerService([
          const AgentAction.callTool(
            ToolCall(
              toolName: 'search_chat_history',
              arguments: {'query': '数据库版本'},
            ),
          ),
          const AgentAction.callTool(
            ToolCall(
              toolName: 'create_reminder',
              arguments: {'title': '同步 schema 变更'},
            ),
          ),
        ]),
        turnRepository: turnRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: _AlwaysStopVerifier(),
        toolCallService: _SequencedToolCallService([
          const ToolPreparationResult(
            toolInvocation: ToolInvocation(
              toolName: 'search_chat_history',
              arguments: {'query': '数据库版本'},
              status: ToolInvocationStatus.running,
              summary: '正在执行工具：搜索历史',
              requiresConfirmation: false,
            ),
            toolResult: ToolResult(
              toolName: 'search_chat_history',
              status: ToolExecutionStatus.success,
              summary: '数据库版本是 7',
            ),
          ),
          const ToolPreparationResult(
            toolInvocation: ToolInvocation(
              toolName: 'create_reminder',
              arguments: {'title': '同步 schema 变更'},
              status: ToolInvocationStatus.awaitingConfirmation,
              summary: '准备执行工具：创建提醒',
              requiresConfirmation: true,
            ),
            toolResult: null,
          ),
        ]),
        limits: const AgentLoopLimits(maxIterations: 4),
        chatStorage: _NoopChatStorage(),
      );

      final emitted = await harness
          .runTurn(
            turn: turn,
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      expect(
        emitted.map((event) => event.eventType),
        containsAllInOrder([
          ChatEventType.userMessage,
          ChatEventType.assistantToolCall,
          ChatEventType.toolExecutionStarted,
          ChatEventType.toolResult,
          ChatEventType.assistantToolCall,
          ChatEventType.assistantToolConfirmation,
        ]),
      );
      expect((await turnRepository.getTurn(6))!.status,
          ChatTurnStatus.awaitingToolConfirmation);
      expect((await turnRepository.getTurn(6))!.toolCallCount, 1);
    });

    test(
        'records planner request failure as turn status and surfaces failure message as final answer',
        () async {
      final eventRepository = _InMemoryChatEventRepository();
      final turnRepository = _InMemoryChatTurnRepository();
      final turn = ChatTurn(
        id: 7,
        groupId: 1,
        status: ChatTurnStatus.running,
        userInput: '帮我联网查最新进展',
      );
      await turnRepository.createTurn(turn);

      final harness = TurnHarness(
        plannerService: _FakePlannerService([
          const AgentAction.respond(
            '抱歉，我暂时无法规划下一步动作，请直接重试。',
            diagnosticCode: 'planner_request_failed',
          ),
        ]),
        turnRepository: turnRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: _AlwaysStopVerifier(),
        toolCallService: _FakeToolCallService(
          executeResult: const ToolPreparationResult.noTool(),
        ),
        limits: const AgentLoopLimits(maxIterations: 4),
        chatStorage: _NoopChatStorage(),
      );

      final emitted = await harness
          .runTurn(
            turn: turn,
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      expect(
        emitted.map((event) => event.eventType),
        containsAllInOrder([
          ChatEventType.userMessage,
          ChatEventType.turnStatus,
          ChatEventType.finalAnswer,
        ]),
      );
      expect(
        emitted
            .where((event) => event.eventType == ChatEventType.turnStatus)
            .map((event) => event.content),
        contains('planner_request_failed'),
      );
      expect(emitted.last.isFailedAnswer, isTrue);
      expect((await turnRepository.getTurn(7))!.status, ChatTurnStatus.failed);
      expect(
        emitted
            .where((event) => event.eventType == ChatEventType.finalAnswer)
            .map((event) => event.content),
        contains('抱歉，我暂时无法规划下一步动作，请直接重试。'),
      );
    });

    test(
        'passes compact tool summary into the next planner iteration transcript',
        () async {
      final eventRepository = _InMemoryChatEventRepository();
      final turnRepository = _InMemoryChatTurnRepository();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 8,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '帮我联网搜索 Claude 最新进展',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;
      final plannerService = _FakePlannerService([
        const AgentAction.callTool(
          ToolCall(
            toolName: 'web_search',
            arguments: {'query': 'Claude latest news'},
          ),
          diagnosticCode: 'planner_action_call_tool',
        ),
        const AgentAction.respond(
          '基于搜索结果总结',
          diagnosticCode: 'planner_action_respond',
        ),
      ]);

      final harness = TurnHarness(
        plannerService: plannerService,
        turnRepository: turnRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: _AlwaysStopVerifier(),
        toolCallService: _FakeToolCallService(
          executeResult: const ToolPreparationResult(
            toolInvocation: ToolInvocation(
              toolName: 'web_search',
              arguments: {'query': 'Claude latest news'},
              status: ToolInvocationStatus.running,
              summary: '正在执行工具：联网搜索',
              requiresConfirmation: false,
            ),
            toolResult: ToolResult(
              toolName: 'web_search',
              status: ToolExecutionStatus.success,
              summary: '已执行联网搜索',
              data: {
                'query': 'Claude latest news',
                'results': [
                  {
                    'title': 'Claude 3.7 Sonnet announced',
                    'snippet': 'Anthropic introduced a hybrid reasoning model.',
                    'url': 'https://example.com/claude-3-7',
                    'source': 'example.com',
                  },
                ],
              },
            ),
          ),
        ),
        limits: const AgentLoopLimits(maxIterations: 4),
        chatStorage: _NoopChatStorage(),
      );

      await harness
          .runTurn(
            turn: turn,
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      expect(plannerService.capturedTranscripts, hasLength(2));
      final toolResultContent = plannerService.capturedTranscripts[1]
          .where((event) => event.eventType == ChatEventType.toolResult)
          .single
          .content;
      expect(toolResultContent, '已执行联网搜索');
      expect(toolResultContent, isNot(contains('Claude 3.7 Sonnet announced')));
      expect(
        toolResultContent,
        isNot(contains('Anthropic introduced a hybrid reasoning model.')),
      );
    });

    test(
        'keeps tool-result transcript summary compact even when payload has model context',
        () async {
      final eventRepository = _InMemoryChatEventRepository();
      final turnRepository = _InMemoryChatTurnRepository();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 81,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '继续编辑爱好笔记',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;
      final plannerService = _FakePlannerService([
        const AgentAction.callTool(
          ToolCall(
            toolName: 'Edit',
            arguments: {
              'file_path': 'my_hobbies.md',
              'old_string': '篮球',
              'new_string': '篮球\n游戏',
            },
          ),
          diagnosticCode: 'planner_action_call_tool',
        ),
        const AgentAction.respond(
          '编辑完成',
          diagnosticCode: 'planner_action_respond',
        ),
      ]);

      final harness = TurnHarness(
        plannerService: plannerService,
        turnRepository: turnRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: _AlwaysStopVerifier(),
        toolCallService: _FakeToolCallService(
          executeResult: const ToolPreparationResult(
            toolInvocation: ToolInvocation(
              toolName: 'Edit',
              arguments: {
                'file_path': 'my_hobbies.md',
                'old_string': '篮球',
                'new_string': '篮球\n游戏',
              },
              status: ToolInvocationStatus.running,
              summary: '正在执行工具：编辑文件',
              requiresConfirmation: false,
            ),
            toolResult: ToolResult(
              toolName: 'Edit',
              status: ToolExecutionStatus.success,
              summary: '已编辑文件：my_hobbies.md',
              data: {
                'filePath': 'agent/my_hobbies.md',
                'message': '已编辑文件：agent/my_hobbies.md',
              },
            ),
          ),
        ),
        limits: const AgentLoopLimits(maxIterations: 4),
        chatStorage: _NoopChatStorage(),
      );

      await harness
          .runTurn(
            turn: turn,
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      final toolResultContent = plannerService.capturedTranscripts[1]
          .where((event) => event.eventType == ChatEventType.toolResult)
          .single
          .content;
      expect(
        toolResultContent,
        '已编辑文件：my_hobbies.md',
      );
    });

    test(
        'records intermediate planner assistant text before executing provider-native tool calls',
        () async {
      final eventRepository = _InMemoryChatEventRepository();
      final turnRepository = _InMemoryChatTurnRepository();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 8,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '帮我查数据库版本',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;
      final plannerService = _NativeDecisionPlannerService([
        const ModelTurnDecision(
          toolCalls: [
            ModelToolCall(
              providerCallId: 'call_1',
              toolName: 'search_chat_history',
              arguments: {'query': '数据库版本'},
              sequence: 1,
            ),
          ],
          assistantMessage: '我先查一下数据库版本。',
          providerState: {'response_id': 'resp_1'},
          isTerminal: false,
        ),
        const ModelTurnDecision(
          toolCalls: [],
          assistantMessage: '我已经拿到结果了，开始整理最终答复。',
          providerState: {'response_id': 'resp_2'},
          isTerminal: true,
        ),
      ]);
      final harness = TurnHarness(
        plannerService: plannerService,
        turnRepository: turnRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: _AlwaysStopVerifier(),
        toolCallService: _FakeToolCallService(
          executeResult: const ToolPreparationResult(
            toolInvocation: ToolInvocation(
              toolName: 'search_chat_history',
              arguments: {'query': '数据库版本'},
              status: ToolInvocationStatus.running,
              summary: '正在执行工具：搜索历史',
              requiresConfirmation: false,
            ),
            toolResult: ToolResult(
              toolName: 'search_chat_history',
              status: ToolExecutionStatus.success,
              summary: '已找到数据库版本是 7',
              data: {'query': '数据库版本', 'matchCount': 1},
            ),
          ),
        ),
        limits: const AgentLoopLimits(maxIterations: 4),
        chatStorage: _NoopChatStorage(),
      );

      final emitted = await harness
          .runTurn(
            turn: turn,
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      expect(
        emitted.map((event) => event.eventType),
        containsAllInOrder([
          ChatEventType.userMessage,
          ChatEventType.assistantPlannerMessage,
          ChatEventType.turnStatus,
          ChatEventType.assistantToolCall,
          ChatEventType.toolExecutionStarted,
          ChatEventType.toolResult,
        ]),
      );
      final plannerMessage = emitted.firstWhere(
        (event) => event.eventType == ChatEventType.assistantPlannerMessage,
      );
      expect(plannerMessage.content, '我先查一下数据库版本。');
      final toolCallIndex = emitted.indexWhere(
        (event) => event.eventType == ChatEventType.assistantToolCall,
      );
      final plannerMessageIndex = emitted.indexWhere(
        (event) => event.eventType == ChatEventType.assistantPlannerMessage,
      );
      expect(plannerMessageIndex, lessThan(toolCallIndex));
    });

    test(
        'executes multiple provider-native tool calls and completes without extra final-answer synthesis',
        () async {
      final eventRepository = _InMemoryChatEventRepository();
      final turnRepository = _InMemoryChatTurnRepository();
      final stepRepository = _InMemoryChatTurnStepRepository();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 9,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '先从聊天记录里找出数据库版本和发版时间，保存成笔记，再提醒我今晚 8 点同步给测试同学',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;
      final plannerService = _NativeDecisionPlannerService([
        const ModelTurnDecision(
          toolCalls: [
            ModelToolCall(
              providerCallId: 'call_1',
              toolName: 'search_chat_history',
              arguments: {'query': '数据库版本 发版时间'},
              sequence: 1,
            ),
            ModelToolCall(
              providerCallId: 'call_2',
              toolName: 'Write',
              arguments: {
                'file_path': 'notes/db-version.md',
                'content': '数据库版本 7，发版时间 2026-04-12 10:00',
              },
              sequence: 2,
            ),
            ModelToolCall(
              providerCallId: 'call_3',
              toolName: 'create_reminder',
              arguments: {
                'title': '同步数据库版本确认给测试同学',
                'dueAt': '2026-04-13T20:00:00+08:00',
              },
              sequence: 3,
            ),
          ],
          assistantMessage: null,
          providerState: {'response_id': 'resp_1'},
          isTerminal: false,
        ),
        const ModelTurnDecision(
          toolCalls: [],
          assistantMessage: '全部步骤已完成，请整理最终答复',
          providerState: {'response_id': 'resp_2'},
          isTerminal: true,
        ),
      ]);
      final harness = TurnHarness(
        plannerService: plannerService,
        turnRepository: turnRepository,
        turnStepRepository: stepRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: _AlwaysStopVerifier(),
        toolCallService: _SequencedToolCallService([
          const ToolPreparationResult(
            toolInvocation: ToolInvocation(
              toolName: 'search_chat_history',
              arguments: {'query': '数据库版本 发版时间'},
              status: ToolInvocationStatus.running,
              summary: '正在执行工具：搜索历史',
              requiresConfirmation: false,
            ),
            toolResult: ToolResult(
              toolName: 'search_chat_history',
              status: ToolExecutionStatus.success,
              summary: '已执行：搜索历史记录',
              data: {
                'query': '数据库版本 发版时间',
                'matchCount': 1,
                'matches': [
                  {
                    'text': '数据库版本是 7，发版时间是 2026-04-12 10:00',
                    'role': 'assistant',
                    'timestamp': '2026-04-12T10:00:00+08:00',
                  },
                ],
              },
            ),
          ),
          const ToolPreparationResult(
            toolInvocation: ToolInvocation(
              toolName: 'Write',
              arguments: {
                'file_path': 'notes/db-version.md',
                'content': '数据库版本 7，发版时间 2026-04-12 10:00',
              },
              status: ToolInvocationStatus.running,
              summary: '正在执行工具：写入文件',
              requiresConfirmation: false,
            ),
            toolResult: ToolResult(
              toolName: 'Write',
              status: ToolExecutionStatus.success,
              summary: '已写入文件：notes/db-version.md',
              data: {
                'filePath': 'notes/db-version.md',
              },
            ),
          ),
          const ToolPreparationResult(
            toolInvocation: ToolInvocation(
              toolName: 'create_reminder',
              arguments: {
                'title': '同步数据库版本确认给测试同学',
                'dueAt': '2026-04-13T20:00:00+08:00',
              },
              status: ToolInvocationStatus.running,
              summary: '正在执行工具：创建提醒',
              requiresConfirmation: false,
            ),
            toolResult: ToolResult(
              toolName: 'create_reminder',
              status: ToolExecutionStatus.success,
              summary: '已创建提醒：今晚 8 点同步给测试同学',
              data: {
                'title': '同步数据库版本确认给测试同学',
                'dueAt': '2026-04-13T20:00:00+08:00',
              },
            ),
          ),
        ]),
        limits: const AgentLoopLimits(maxIterations: 4),
        chatStorage: _NoopChatStorage(),
      );

      final emitted = await harness
          .runTurn(
            turn: turn,
            config: ChatConfig(systemPrompt: ''),
          )
          .toList();

      expect(plannerService.nativeDecisionCalls, 2);
      final toolResults = emitted
          .where((event) => event.eventType == ChatEventType.toolResult)
          .toList(growable: false);
      expect(toolResults, hasLength(3));
      expect(toolResults.map((event) => event.content), [
        '已执行：搜索历史记录',
        '已写入文件：notes/db-version.md',
        '已创建提醒：今晚 8 点同步给测试同学',
      ]);
      expect(
        toolResults.map((event) => event.content).join('\n'),
        isNot(contains('命中历史消息')),
      );

      final persistedSteps = await stepRepository.listSteps(turnId);
      expect(persistedSteps, hasLength(3));
      expect(
        persistedSteps
            .map((step) => step.providerCallId)
            .toList(growable: false),
        ['call_1', 'call_2', 'call_3'],
      );
      expect(
        persistedSteps.map((step) => step.toolName).toList(growable: false),
        ['search_chat_history', 'Write', 'create_reminder'],
      );
      expect(
        toolResults
            .map((event) => event.payloadJson?['providerCallId'])
            .toList(growable: false),
        ['call_1', 'call_2', 'call_3'],
      );

      final finalAnswerEvent = emitted.firstWhere(
        (event) => event.eventType == ChatEventType.finalAnswer,
      );
      expect(finalAnswerEvent.content, '全部步骤已完成，请整理最终答复');

      final persistedTurn = (await turnRepository.getTurn(turnId))!;
      expect(
        persistedTurn.providerStyle,
        ChatTurnProviderStyle.openaiResponses,
      );
      expect(persistedTurn.modelName, 'gpt-5.4');
      expect(
        persistedTurn.providerStateJson,
        containsPair('response_id', 'resp_2'),
      );
    });
  });
}

Future<ToolPolicyService> _createToolPolicyService() async {
  SharedPreferences.setMockInitialValues({});
  final preferences = await SharedPreferences.getInstance();
  return ToolPolicyService(
    repository: AppSettingsRepository(
      preferences,
      localDefaultsLoader: () async => null,
    ),
  );
}

class _FakePlannerService extends AgentPlannerService {
  final Queue<AgentAction> actions;
  final List<List<ChatEvent>> capturedTranscripts = [];

  _FakePlannerService(List<AgentAction> actions)
      : actions = Queue<AgentAction>.from(actions),
        super(llm: _NoopBaseLLM());

  @override
  Future<ModelTurnDecision?> planNextDecision({
    required ChatTurn turn,
    required List<ChatEvent> transcript,
    required List<ChatTurnStep> steps,
    required ChatConfig config,
    required AgentLoopLimits limits,
    required List<PlannerContextCarrier> carriers,
    String? historyReminder,
    void Function()? onRequestDispatched,
    required ChatTurnProviderStyle activeApiStyle,
    required bool currentTurnRunning,
  }) async {
    capturedTranscripts.add(List<ChatEvent>.from(transcript));
    return _decisionFromAction(actions.removeFirst());
  }
}

SessionTokenBudgetService _testTokenBudgetService({
  required int maxContextTokens,
  required int reservedOutputTokens,
  required int safetyMarginTokens,
}) {
  return SessionTokenBudgetService(
    modelBudgetRegistry: ModelBudgetRegistry(
      profiles: const {},
      familyProfiles: const {},
      fallbackProfile: ModelBudgetProfile(
        modelId: 'test-fallback',
        maxContextTokens: maxContextTokens,
        reservedOutputTokens: reservedOutputTokens,
        reasoningReserveTokens: 0,
        safetyMarginTokens: safetyMarginTokens,
        compactionConfig: const ContextCompactionConfig(
          autoCompactBufferTokens: 0,
        ),
      ),
    ),
  );
}

class _NativeDecisionPlannerService extends AgentPlannerService {
  final Queue<ModelTurnDecision> decisions;
  int nativeDecisionCalls = 0;

  _NativeDecisionPlannerService(List<ModelTurnDecision> decisions)
      : decisions = Queue<ModelTurnDecision>.from(decisions),
        super(llm: _NoopBaseLLM());

  @override
  Future<ModelTurnDecision?> planNextDecision({
    required ChatTurn turn,
    required List<ChatEvent> transcript,
    required List<ChatTurnStep> steps,
    required ChatConfig config,
    required AgentLoopLimits limits,
    required List<PlannerContextCarrier> carriers,
    String? historyReminder,
    void Function()? onRequestDispatched,
    required ChatTurnProviderStyle activeApiStyle,
    required bool currentTurnRunning,
  }) async {
    nativeDecisionCalls += 1;
    final decision = decisions.removeFirst();
    return decision.copyWith(
      providerStyle:
          decision.providerStyle ?? ChatTurnProviderStyle.openaiResponses,
      modelName: decision.modelName ?? 'gpt-5.4',
    );
  }
}

class _RecordingDecisionPlannerService extends AgentPlannerService {
  final Queue<ModelTurnDecision> decisions;
  final bool fillMissingRuntimeMetadata;
  final List<List<ChatMessage>?> capturedPlannerMessages = [];
  int planCalls = 0;

  _RecordingDecisionPlannerService(
    List<ModelTurnDecision> decisions, {
    this.fillMissingRuntimeMetadata = true,
  })  : decisions = Queue<ModelTurnDecision>.from(decisions),
        super(llm: _NoopBaseLLM());

  @override
  Future<ModelTurnDecision?> planNextDecision({
    required ChatTurn turn,
    required List<ChatEvent> transcript,
    required List<ChatTurnStep> steps,
    required ChatConfig config,
    required AgentLoopLimits limits,
    required List<PlannerContextCarrier> carriers,
    String? historyReminder,
    void Function()? onRequestDispatched,
    required ChatTurnProviderStyle activeApiStyle,
    required bool currentTurnRunning,
  }) async {
    planCalls += 1;
    capturedPlannerMessages.add(
      carriers.isEmpty
          ? null
          : [
              for (final c in carriers)
                if (c is SyntheticCarrier)
                  ChatMessage(
                      text: c.content,
                      role: c.role == SyntheticRole.user
                          ? MessageRole.user
                          : c.role == SyntheticRole.system
                              ? MessageRole.system
                              : MessageRole.user)
                else if (c is RawAssistantCarrier)
                  ChatMessage(
                      text: (c.rawJson['content'] as String?) ?? '',
                      role: MessageRole.assistant)
            ],
    );
    final decision = decisions.removeFirst();
    if (!fillMissingRuntimeMetadata) {
      return decision;
    }
    return decision.copyWith(
      providerStyle:
          decision.providerStyle ?? ChatTurnProviderStyle.openaiResponses,
      modelName: decision.modelName ?? 'gpt-5.4',
    );
  }
}

class _QueueingDecisionPlannerService extends _RecordingDecisionPlannerService {
  final FollowUpDispatchQueue queue;
  final int queueAfterCall;
  final SendMessageRequest queuedRequest;

  _QueueingDecisionPlannerService({
    required this.queue,
    required this.queueAfterCall,
    required this.queuedRequest,
    required List<ModelTurnDecision> decisions,
  }) : super(decisions);

  @override
  Future<ModelTurnDecision?> planNextDecision({
    required ChatTurn turn,
    required List<ChatEvent> transcript,
    required List<ChatTurnStep> steps,
    required ChatConfig config,
    required AgentLoopLimits limits,
    required List<PlannerContextCarrier> carriers,
    String? historyReminder,
    void Function()? onRequestDispatched,
    required ChatTurnProviderStyle activeApiStyle,
    required bool currentTurnRunning,
  }) async {
    final decision = await super.planNextDecision(
      turn: turn,
      transcript: transcript,
      steps: steps,
      config: config,
      limits: limits,
      carriers: carriers,
      historyReminder: historyReminder,
      onRequestDispatched: onRequestDispatched,
      activeApiStyle: activeApiStyle,
      currentTurnRunning: currentTurnRunning,
    );
    if (planCalls == queueAfterCall) {
      queue.enqueue(groupId: turn.groupId, request: queuedRequest);
    }
    return decision;
  }
}

class _FixtureToolHandler extends ToolHandler {
  @override
  final ToolDefinition definition;
  final ToolResult Function(ToolExecutionContext) _run;

  _FixtureToolHandler(String name, this._run, {bool explicitApproval = false})
      : definition = ToolDefinition(
          name: name,
          requiresExplicitApproval: explicitApproval,
          isConcurrencySafe: true,
          argumentSchema: const ToolArgumentSchema(
            properties: {
              'input':
                  ToolArgumentProperty.string(description: 'Sample input.'),
            },
            required: ['input'],
          ),
        );

  @override
  Future<ToolArgumentResolution> normalizeArguments({
    required Map<String, dynamic> rawArguments,
    required String userMessage,
    required List<ChatMessage> history,
    required DateTime now,
  }) async =>
      ToolArgumentResolution.valid(rawArguments);

  @override
  Future<ToolResult> execute(ToolExecutionContext context) async =>
      _run(context);
}

class _QueuedNativeDecisionLLM implements BaseLLM {
  final Queue<ModelTurnDecision> decisions;
  final offeredTools = <Set<String>>[];
  List<PlannerContextCarrier> lastCarriers = const [];
  Future<void> Function()? onNextRequest;

  _QueuedNativeDecisionLLM(List<ModelTurnDecision> decisions)
      : decisions = Queue<ModelTurnDecision>.from(decisions);

  @override
  Map<String, dynamic> get config => const {};

  @override
  String getModelName(ChatConfig config) => 'queued-native-decision';

  @override
  Future<ModelTurnDecision?> planTurnDecision({
    required List<PlannerContextCarrier> carriers,
    required ChatTurnProviderStyle activeApiStyle,
    required bool currentTurnRunning,
    required ChatConfig config,
    required List<PlannerToolOption> availableTools,
    void Function(LlmRetryProgress progress)? onRetryScheduled,
  }) async {
    if (decisions.isEmpty) {
      throw StateError('No more queued native decisions');
    }
    offeredTools.add(availableTools.map((tool) => tool.name).toSet());
    lastCarriers = carriers;
    final onRequest = onNextRequest;
    onNextRequest = null;
    if (onRequest != null) await onRequest();
    return decisions.removeFirst();
  }

  @override
  Future<String> summarizeConversation(List<ChatMessage> messages) async =>
      'summary';

  @override
  Future<String> processWebpageContent({
    required String webpageContent,
    required String prompt,
  }) async =>
      '';
}

class _AssertingLoopPlannerLLM implements BaseLLM {
  int planCalls = 0;

  @override
  Map<String, dynamic> get config => const {};

  @override
  String getModelName(ChatConfig config) => 'gpt-5.4';

  @override
  Future<ModelTurnDecision?> planTurnDecision({
    required List<PlannerContextCarrier> carriers,
    required ChatTurnProviderStyle activeApiStyle,
    required bool currentTurnRunning,
    required ChatConfig config,
    required List<PlannerToolOption> availableTools,
    void Function(LlmRetryProgress progress)? onRetryScheduled,
  }) async {
    planCalls += 1;
    final joinedText = carriers
        .map((c) => c is SyntheticCarrier
            ? c.content
            : c is RawAssistantCarrier
                ? ((c.rawJson['content'] as String?) ?? '')
                : '')
        .join('\n');

    if (planCalls == 1) {
      expect(joinedText, contains('历史结论：数据库版本线索在发布记录里。'));
      expect(joinedText, contains('继续确认版本并整理结果'));
      expect(
        availableTools.map((tool) => tool.name).toList(),
        containsAll(['search_chat_history', 'Write']),
      );
      return const ModelTurnDecision(
        toolCalls: [
          ModelToolCall(
            providerCallId: 'call_1',
            toolName: 'search_chat_history',
            arguments: {'query': '数据库版本'},
            sequence: 1,
          ),
        ],
        assistantMessage: '我先检索历史记录。',
        diagnosticCode: 'planner_action_call_tool',
        providerState: {'response_id': 'resp_1'},
        providerStyle: ChatTurnProviderStyle.openaiResponses,
        modelName: 'gpt-5.4',
        isTerminal: false,
      );
    }

    if (planCalls == 2) {
      expect(joinedText, contains('search_chat_history'));
      expect(joinedText, contains('数据库版本'));
      expect(joinedText, contains('search_chat_history query: 数据库版本'));
      expect(joinedText, contains('1. 数据库版本是 7'));
      return const ModelTurnDecision(
        toolCalls: [
          ModelToolCall(
            providerCallId: 'call_2',
            toolName: 'Write',
            arguments: {
              'file_path': 'notes/version.md',
              'content': '数据库版本是 7',
            },
            sequence: 1,
          ),
        ],
        assistantMessage: '我把确认结果写入文件。',
        diagnosticCode: 'planner_action_call_tool',
        providerState: {'response_id': 'resp_2'},
        providerStyle: ChatTurnProviderStyle.openaiResponses,
        modelName: 'gpt-5.4',
        isTerminal: false,
      );
    }

    expect(planCalls, 3);
    expect(joinedText, contains('Write'));
    expect(joinedText, contains('notes/version.md'));
    expect(joinedText, contains('Write path: notes/version.md'));
    return const ModelTurnDecision(
      toolCalls: [],
      assistantMessage: '数据库版本已确认，并已记录到 notes/version.md。',
      diagnosticCode: 'planner_action_respond',
      providerState: {'response_id': 'resp_3'},
      providerStyle: ChatTurnProviderStyle.openaiResponses,
      modelName: 'gpt-5.4',
      isTerminal: true,
    );
  }

  @override
  Future<String> summarizeConversation(List<ChatMessage> messages) async =>
      'summary';

  @override
  Future<String> processWebpageContent({
    required String webpageContent,
    required String prompt,
  }) async =>
      '';
}

class _AssertingQuestionLoopPlannerLLM implements BaseLLM {
  int planCalls = 0;

  @override
  Map<String, dynamic> get config => const {};

  @override
  String getModelName(ChatConfig config) => 'gpt-5.4';

  @override
  Future<ModelTurnDecision?> planTurnDecision({
    required List<PlannerContextCarrier> carriers,
    required ChatTurnProviderStyle activeApiStyle,
    required bool currentTurnRunning,
    required ChatConfig config,
    required List<PlannerToolOption> availableTools,
    void Function(LlmRetryProgress progress)? onRetryScheduled,
  }) async {
    planCalls += 1;
    final joinedText = carriers
        .map((c) => c is SyntheticCarrier
            ? c.content
            : c is RawAssistantCarrier
                ? ((c.rawJson['content'] as String?) ?? '')
                : '')
        .join('\n');

    if (planCalls == 1) {
      expect(joinedText, contains('帮我确定存储方案'));
      expect(availableTools.map((tool) => tool.name),
          contains('ask_user_question'));
      return const ModelTurnDecision(
        toolCalls: [
          ModelToolCall(
            providerCallId: 'ask_call_1',
            toolName: 'ask_user_question',
            arguments: {
              'questions': [
                {
                  'id': 'storage_layer',
                  'header': 'Storage',
                  'question': 'Which storage layer should we use?',
                  'multiSelect': false,
                  'options': [
                    {
                      'label': 'SQLite',
                      'description': 'Local relational store',
                    },
                  ],
                },
              ],
            },
            sequence: 1,
          ),
        ],
        assistantMessage: null,
        diagnosticCode: 'planner_action_call_tool',
        providerState: {'response_id': 'resp_ask_1'},
        providerStyle: ChatTurnProviderStyle.openaiResponses,
        modelName: 'gpt-5.4',
        isTerminal: false,
      );
    }

    expect(planCalls, 2);
    expect(joinedText, contains('Storage: SQLite'));
    expect(joinedText, contains('SQLite'));
    return const ModelTurnDecision(
      toolCalls: [],
      assistantMessage: '建议采用 SQLite 作为当前方案。',
      diagnosticCode: 'planner_action_respond',
      providerState: {'response_id': 'resp_ask_2'},
      providerStyle: ChatTurnProviderStyle.openaiResponses,
      modelName: 'gpt-5.4',
      isTerminal: true,
    );
  }

  @override
  Future<String> summarizeConversation(List<ChatMessage> messages) async =>
      'summary';

  @override
  Future<String> processWebpageContent({
    required String webpageContent,
    required String prompt,
  }) async =>
      '';
}

ModelTurnDecision _decisionFromAction(AgentAction action) {
  if (action.type == AgentActionType.callTool && action.toolCall != null) {
    return ModelTurnDecision(
      toolCalls: [
        ModelToolCall(
          toolName: action.toolCall!.toolName,
          arguments: action.toolCall!.arguments,
          sequence: 1,
        ),
      ],
      assistantMessage: null,
      diagnosticCode: action.diagnosticCode ?? 'planner_action_call_tool',
      providerState: const {},
      providerStyle: null,
      modelName: null,
      isTerminal: false,
    );
  }

  return ModelTurnDecision(
    toolCalls: const [],
    assistantMessage: action.response,
    diagnosticCode: action.diagnosticCode ?? 'planner_action_respond',
    providerState: const {},
    providerStyle: null,
    modelName: null,
    isTerminal: true,
  );
}

class _AlwaysStopVerifier extends TurnVerifier {
  @override
  Future<StopVerificationResult> verifyCanStop({
    required ChatTurn turn,
    required List<ChatEvent> transcript,
    List<ChatTurnStep> steps = const [],
    required String latestAssistantText,
    required AgentLoopLimits limits,
  }) async {
    return const StopVerificationResult(canStop: true, reason: 'done');
  }
}

class _NeverStopVerifier extends TurnVerifier {
  @override
  Future<StopVerificationResult> verifyCanStop({
    required ChatTurn turn,
    required List<ChatEvent> transcript,
    List<ChatTurnStep> steps = const [],
    required String latestAssistantText,
    required AgentLoopLimits limits,
  }) async {
    return const StopVerificationResult(
      canStop: false,
      reason: 'needs_more_work',
    );
  }
}

class _FakeToolCallService extends ToolCallService {
  final ToolPreparationResult executeResult;
  final Map<String, ToolDefinition> definitionsByName;
  int executeInvocationCount = 0;

  _FakeToolCallService({
    required this.executeResult,
    this.definitionsByName = const {},
  }) : super(
          toolExecutor: ToolExecutor(chatStorage: _NoopChatStorage()),
        );

  @override
  ToolDefinition? findDefinition(String toolName) {
    return definitionsByName[toolName] ?? super.findDefinition(toolName);
  }

  @override
  Future<ToolPreparationResult> executeToolInvocation({
    required int groupId,
    required ToolInvocation invocation,
    bool trustTool = false,
    String? turnId,
    List<ChatEvent> currentTurnEvents = const <ChatEvent>[],
    LLMConfig? sideRuntimeConfigOverride,
    bool sideModelUnavailable = false,
    LocalAgentToolExecution? localAgentExecution,
    bool Function()? isCancellationRequested,
    ToolExecutionStartedCallback? onExecutionStarted,
  }) async {
    if (onExecutionStarted != null && executeResult.executionStarted) {
      await onExecutionStarted(
        invocation: executeResult.toolInvocation ?? invocation,
        toolAccess: executeResult.toolAccess ??
            const ToolAccessSnapshot(
              definition: ToolDefinition(
                name: 'fake_tool',
                title: 'fake_tool',
              ),
              executionDecision: ToolPolicyDecision.autoRun,
              executionPolicyLabel: 'auto_run',
              isVisibleToPlanner: true,
            ),
      );
    }
    executeInvocationCount += 1;
    return executeResult;
  }
}

class _SequencedToolCallService extends ToolCallService {
  final Queue<ToolPreparationResult> executeResults;

  _SequencedToolCallService(List<ToolPreparationResult> executeResults)
      : executeResults = Queue<ToolPreparationResult>.from(executeResults),
        super(
          toolExecutor: ToolExecutor(chatStorage: _NoopChatStorage()),
        );

  @override
  Future<ToolPreparationResult> executeToolInvocation({
    required int groupId,
    required ToolInvocation invocation,
    bool trustTool = false,
    String? turnId,
    List<ChatEvent> currentTurnEvents = const <ChatEvent>[],
    LLMConfig? sideRuntimeConfigOverride,
    bool sideModelUnavailable = false,
    LocalAgentToolExecution? localAgentExecution,
    bool Function()? isCancellationRequested,
    ToolExecutionStartedCallback? onExecutionStarted,
  }) async {
    final result = executeResults.removeFirst();
    if (onExecutionStarted != null && result.executionStarted) {
      await onExecutionStarted(
        invocation: result.toolInvocation ?? invocation,
        toolAccess: result.toolAccess ??
            const ToolAccessSnapshot(
              definition: ToolDefinition(
                name: 'fake_tool',
                title: 'fake_tool',
              ),
              executionDecision: ToolPolicyDecision.autoRun,
              executionPolicyLabel: 'auto_run',
              isVisibleToPlanner: true,
            ),
      );
    }
    return result;
  }
}

class _ThrowingToolCallService extends ToolCallService {
  final ToolInvocation invocation;
  final Object error;

  _ThrowingToolCallService({
    required this.invocation,
    required this.error,
  }) : super(
          toolExecutor: ToolExecutor(chatStorage: _NoopChatStorage()),
        );

  @override
  Future<ToolPreparationResult> executeToolInvocation({
    required int groupId,
    required ToolInvocation invocation,
    bool trustTool = false,
    String? turnId,
    List<ChatEvent> currentTurnEvents = const <ChatEvent>[],
    LLMConfig? sideRuntimeConfigOverride,
    bool sideModelUnavailable = false,
    LocalAgentToolExecution? localAgentExecution,
    bool Function()? isCancellationRequested,
    ToolExecutionStartedCallback? onExecutionStarted,
  }) async {
    if (onExecutionStarted != null) {
      await onExecutionStarted(
        invocation: this.invocation,
        toolAccess: const ToolAccessSnapshot(
          definition: ToolDefinition(
            name: 'create_reminder',
            title: 'create_reminder',
          ),
          executionDecision: ToolPolicyDecision.autoRun,
          executionPolicyLabel: 'auto_run',
          isVisibleToPlanner: true,
        ),
      );
    }
    throw error;
  }
}

class _InMemoryChatTurnRepository extends ChatTurnRepository {
  final Map<int, ChatTurn> turns = {};

  _InMemoryChatTurnRepository() : super(_NoopChatStorage());

  @override
  Future<int> createTurn(ChatTurn turn) async {
    final id = turn.id ?? turns.length + 1;
    turns[id] = turn.copyWith(id: id);
    return id;
  }

  @override
  Future<int> createCompactionContinuation(
      int parentTurnId, ChatTurn continuation) async {
    final parent = turns[parentTurnId]!;
    if (parent.status != ChatTurnStatus.running ||
        parent.groupId != continuation.groupId) {
      throw StateError('Invalid compaction owner');
    }
    final id = turns.length + 1;
    turns[id] = continuation.copyWith(id: id);
    turns[parentTurnId] = parent.completeForCompaction(DateTime.now());
    return id;
  }

  @override
  Future<ChatTurn?> getTurn(int id) async => turns[id];

  @override
  Future<List<ChatTurn>> getTurnsByGroup(int groupId) async {
    final matching =
        turns.values.where((turn) => turn.groupId == groupId).toList();
    matching.sort((left, right) {
      final leftId = left.id ?? 0;
      final rightId = right.id ?? 0;
      return leftId.compareTo(rightId);
    });
    return matching;
  }

  @override
  Future<void> markAwaitingToolConfirmation(int turnId) async {
    final turn = turns[turnId]!;
    turns[turnId] = turn.copyWith(
      status: ChatTurnStatus.awaitingToolConfirmation,
      updatedAt: DateTime.now(),
    );
  }

  @override
  Future<void> markAwaitingUserInteraction(int turnId) async {
    final turn = turns[turnId]!;
    turns[turnId] = turn.copyWith(
      status: ChatTurnStatus.awaitingUserInteraction,
      updatedAt: DateTime.now(),
    );
  }

  @override
  Future<void> markRunning(int turnId) async {
    final turn = turns[turnId]!;
    turns[turnId] = turn.copyWith(
      status: ChatTurnStatus.running,
      updatedAt: DateTime.now(),
    );
  }

  @override
  Future<void> incrementIterationAndToolCount(int turnId) async {
    final turn = turns[turnId]!;
    turns[turnId] = turn.copyWith(
      iterationCount: turn.iterationCount + 1,
      toolCallCount: turn.toolCallCount + 1,
      updatedAt: DateTime.now(),
    );
  }

  @override
  Future<void> incrementToolCallCount(int turnId, {int by = 1}) async {
    final turn = turns[turnId]!;
    turns[turnId] = turn.copyWith(
      toolCallCount: turn.toolCallCount + by,
      updatedAt: DateTime.now(),
    );
  }

  @override
  Future<void> markCompleted(
    int turnId, {
    String? stopReason,
    String? finalResponseText,
  }) async {
    final turn = turns[turnId]!;
    turns[turnId] = turn.copyWith(
      status: ChatTurnStatus.completed,
      stopReason: stopReason,
      finalResponseText: finalResponseText,
      completedAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
  }

  @override
  Future<void> markFailed(int turnId, {String? errorMessage}) async {
    final turn = turns[turnId]!;
    turns[turnId] = turn.copyWith(
      status: ChatTurnStatus.failed,
      errorMessage: errorMessage,
      updatedAt: DateTime.now(),
    );
  }

  @override
  Future<void> incrementIteration(int turnId) async {
    final turn = turns[turnId]!;
    turns[turnId] = turn.copyWith(
      iterationCount: turn.iterationCount + 1,
      updatedAt: DateTime.now(),
    );
  }

  @override
  Future<void> updateRuntimeState(
    int turnId, {
    ChatTurnProviderStyle? providerStyle,
    String? modelName,
    Map<String, dynamic>? providerStateJson,
  }) async {
    final turn = turns[turnId]!;
    turns[turnId] = turn.copyWith(
      providerStyle: providerStyle ?? turn.providerStyle,
      modelName: modelName ?? turn.modelName,
      providerStateJson: providerStateJson ?? turn.providerStateJson,
      updatedAt: DateTime.now(),
    );
  }
}

class _InMemoryChatTurnStepRepository extends ChatTurnStepRepository {
  final Map<int, ChatTurnStep> steps = {};

  _InMemoryChatTurnStepRepository() : super(_NoopChatStorage());

  @override
  Future<int> createStep(ChatTurnStep step) async {
    final id = step.id ?? steps.length + 1;
    steps[id] = step.copyWith(id: id);
    return id;
  }

  @override
  Future<List<ChatTurnStep>> listSteps(int turnId) async {
    final matching =
        steps.values.where((step) => step.turnId == turnId).toList();
    matching.sort((left, right) => left.stepIndex.compareTo(right.stepIndex));
    return matching;
  }

  @override
  Future<ChatTurnStep?> getStep(int id) async => steps[id];

  @override
  Future<void> updateStep(ChatTurnStep step) async {
    steps[step.id!] = step;
  }

  @override
  Future<void> markRunning(int stepId) async {
    final step = steps[stepId]!;
    steps[stepId] = step.copyWith(
      status: ChatTurnStepStatus.running,
      updatedAt: DateTime.now(),
    );
  }

  @override
  Future<void> markCompleted(
    int stepId, {
    required String resultSummary,
    Map<String, dynamic>? resultJson,
  }) async {
    final step = steps[stepId]!;
    steps[stepId] = step.copyWith(
      status: ChatTurnStepStatus.completed,
      resultSummary: resultSummary,
      resultJson: resultJson ?? step.resultJson,
      updatedAt: DateTime.now(),
      completedAt: DateTime.now(),
    );
  }

  @override
  Future<void> markFailed(
    int stepId, {
    required String errorCode,
    String? resultSummary,
    Map<String, dynamic>? resultJson,
  }) async {
    final step = steps[stepId]!;
    steps[stepId] = step.copyWith(
      status: ChatTurnStepStatus.failed,
      errorCode: errorCode,
      resultSummary: resultSummary ?? step.resultSummary,
      resultJson: resultJson ?? step.resultJson,
      updatedAt: DateTime.now(),
      completedAt: DateTime.now(),
    );
  }
}

class _InMemoryChatEventRepository extends ChatEventRepository {
  void Function()? onToolExecutionStarted;
  final List<ChatEvent> events = [];

  _InMemoryChatEventRepository() : super(_NoopChatStorage());

  @override
  Future<ChatEvent> appendUserMessage({
    required int turnId,
    required int groupId,
    required String content,
    ChatEventUserMessageKind kind = ChatEventUserMessageKind.start,
    List<ChatAttachment> attachments = const <ChatAttachment>[],
    Map<String, dynamic>? extraPayloadJson,
  }) async {
    return _append(
      turnId: turnId,
      groupId: groupId,
      eventType: ChatEventType.userMessage,
      role: MessageRole.user,
      content: content,
      payloadJson: {
        'userMessageKind': kind.name,
        ...?extraPayloadJson,
        if (attachments.isNotEmpty)
          'attachments':
              attachments.map((attachment) => attachment.toJson()).toList(),
      },
    );
  }

  @override
  Future<ChatEvent> appendToolResult({
    required int turnId,
    required int groupId,
    required String content,
    Map<String, dynamic>? payloadJson,
  }) async {
    return _append(
      turnId: turnId,
      groupId: groupId,
      eventType: ChatEventType.toolResult,
      role: MessageRole.system,
      content: content,
      payloadJson: payloadJson,
    );
  }

  @override
  Future<ChatEvent> appendToolCall({
    required int turnId,
    required int groupId,
    required String toolName,
    required Map<String, dynamic> arguments,
    required String summary,
    Map<String, dynamic>? payloadJson,
  }) async {
    return _append(
      turnId: turnId,
      groupId: groupId,
      eventType: ChatEventType.assistantToolCall,
      role: MessageRole.assistant,
      content: summary,
      payloadJson: payloadJson ??
          {
            'toolName': toolName,
            'arguments': arguments,
          },
    );
  }

  @override
  Future<ChatEvent> appendToolConfirmation({
    required int turnId,
    required int groupId,
    required String toolName,
    required Map<String, dynamic> arguments,
    required String summary,
    Map<String, dynamic>? payloadJson,
  }) async {
    return _append(
      turnId: turnId,
      groupId: groupId,
      eventType: ChatEventType.assistantToolConfirmation,
      role: MessageRole.assistant,
      content: summary,
      payloadJson: payloadJson ??
          {
            'toolName': toolName,
            'arguments': arguments,
          },
    );
  }

  @override
  Future<ChatEvent> appendToolExecutionStarted({
    required int turnId,
    required int groupId,
    required String content,
    Map<String, dynamic>? payloadJson,
  }) async {
    onToolExecutionStarted?.call();
    return _append(
      turnId: turnId,
      groupId: groupId,
      eventType: ChatEventType.toolExecutionStarted,
      role: MessageRole.system,
      content: content,
      payloadJson: payloadJson,
    );
  }

  @override
  Future<ChatEvent> appendAssistantQuestionPrompt({
    required int turnId,
    required int groupId,
    required AskUserQuestionRequest request,
    required String content,
    Map<String, dynamic>? payloadJson,
  }) async {
    return _append(
      turnId: turnId,
      groupId: groupId,
      eventType: ChatEventType.assistantQuestionPrompt,
      role: MessageRole.assistant,
      content: content,
      payloadJson: payloadJson ?? request.toJson(),
    );
  }

  @override
  Future<ChatEvent> appendUserInteractionResult({
    required int turnId,
    required int groupId,
    required AskUserQuestionResponse response,
    required String content,
    Map<String, dynamic>? payloadJson,
  }) async {
    return _append(
      turnId: turnId,
      groupId: groupId,
      eventType: ChatEventType.userInteractionResult,
      role: MessageRole.system,
      content: content,
      payloadJson: payloadJson ?? response.toJson(),
    );
  }

  @override
  Future<ChatEvent> appendToolError({
    required int turnId,
    required int groupId,
    required String content,
    String? errorCode,
    Map<String, dynamic>? payloadJson,
  }) async {
    return _append(
      turnId: turnId,
      groupId: groupId,
      eventType: ChatEventType.toolError,
      role: MessageRole.system,
      content: content,
      status: errorCode,
      payloadJson: payloadJson,
    );
  }

  @override
  Future<ChatEvent> appendAssistantTextDelta({
    required int turnId,
    required int groupId,
    required String content,
  }) async {
    return _append(
      turnId: turnId,
      groupId: groupId,
      eventType: ChatEventType.assistantTextDelta,
      role: MessageRole.assistant,
      content: content,
    );
  }

  @override
  Future<ChatEvent> appendAssistantReasoningDelta({
    required int turnId,
    required int groupId,
    required String content,
    required String scope,
    Map<String, dynamic>? payloadJson,
  }) async {
    return _append(
      turnId: turnId,
      groupId: groupId,
      eventType: ChatEventType.assistantReasoningDelta,
      role: MessageRole.assistant,
      content: content,
      payloadJson: {'scope': scope, ...?payloadJson},
    );
  }

  @override
  Future<ChatEvent> appendAssistantPlannerMessage({
    required int turnId,
    required int groupId,
    required String content,
    Map<String, dynamic>? payloadJson,
  }) async {
    return _append(
      turnId: turnId,
      groupId: groupId,
      eventType: ChatEventType.assistantPlannerMessage,
      role: MessageRole.assistant,
      content: content,
      payloadJson: payloadJson,
    );
  }

  @override
  Future<ChatEvent> appendAssistantTextFinal({
    required int turnId,
    required int groupId,
    required String content,
    Map<String, dynamic>? payloadJson,
  }) async {
    return _append(
      turnId: turnId,
      groupId: groupId,
      eventType: ChatEventType.assistantTextFinal,
      role: MessageRole.assistant,
      content: content,
      payloadJson: payloadJson,
    );
  }

  @override
  Future<ChatEvent> appendAssistantTurnSnapshot({
    required int turnId,
    required int groupId,
    required ChatTurnProviderStyle apiStyle,
    required Map<String, dynamic> rawAssistantMessageJson,
  }) async {
    return _append(
      turnId: turnId,
      groupId: groupId,
      eventType: ChatEventType.assistantTurnSnapshot,
      role: MessageRole.assistant,
      content: '',
      payloadJson: {
        'apiStyle': apiStyle.name,
        'rawAssistantMessage': rawAssistantMessageJson,
      },
    );
  }

  @override
  Future<ChatEvent> appendFinalAnswer({
    required int turnId,
    required int groupId,
    required String content,
    Map<String, dynamic>? payloadJson,
  }) async {
    return _append(
      turnId: turnId,
      groupId: groupId,
      eventType: ChatEventType.finalAnswer,
      role: MessageRole.assistant,
      content: content,
      payloadJson: payloadJson,
    );
  }

  @override
  Future<ChatEvent> appendTurnStatus({
    required int turnId,
    required int groupId,
    required String content,
    int? continuedFromMessageId,
  }) async {
    return _append(
      turnId: turnId,
      groupId: groupId,
      eventType: ChatEventType.turnStatus,
      role: MessageRole.system,
      content: content,
      payloadJson: continuedFromMessageId == null
          ? null
          : {'continuedFromMessageId': continuedFromMessageId},
    );
  }

  @override
  Future<List<ChatEvent>> listEventsByTurn(int turnId) async {
    return events.where((event) => event.turnId == turnId).toList();
  }

  @override
  Future<List<ChatEvent>> listEventsByGroup(int groupId) async {
    return events.where((event) => event.groupId == groupId).toList();
  }

  Future<ChatEvent> _append({
    required int turnId,
    required int groupId,
    required ChatEventType eventType,
    MessageRole? role,
    String? content,
    Map<String, dynamic>? payloadJson,
    String? status,
  }) async {
    final event = ChatEvent(
      id: events.length + 1,
      turnId: turnId,
      groupId: groupId,
      sequence: events.where((item) => item.turnId == turnId).length + 1,
      eventType: eventType,
      role: role,
      content: content,
      payloadJson: payloadJson,
      status: status,
    );
    events.add(event);
    return event;
  }
}

class _FakeDecisionToolCallExecutor implements DecisionToolCallExecutor {
  final List<_DecisionExecutorCall> executeCalls = [];
  final List<DecisionToolExecutionUpdate> updates;

  _FakeDecisionToolCallExecutor({
    this.updates = const [],
  });

  @override
  Stream<DecisionToolExecutionUpdate> executeDecisionToolCalls({
    required ChatTurn turn,
    required ModelTurnDecision decision,
    required ChatConfig config,
    required int consecutiveFailures,
    int? sharedStepId,
    bool Function()? hasTimeRemaining,
  }) async* {
    executeCalls.add(
      _DecisionExecutorCall(
        turn: turn,
        decision: decision,
        consecutiveFailures: consecutiveFailures,
        sharedStepId: sharedStepId,
      ),
    );
    for (final update in updates) {
      yield update;
    }
  }
}

class _DecisionExecutorCall {
  final ChatTurn turn;
  final ModelTurnDecision decision;
  final int consecutiveFailures;
  final int? sharedStepId;

  _DecisionExecutorCall({
    required this.turn,
    required this.decision,
    required this.consecutiveFailures,
    required this.sharedStepId,
  });
}

class _StubSessionContextService extends SessionContextService {
  final List<_PlannerContextCall> calls = [];

  _StubSessionContextService()
      : super(
          chatTurnRepository: _InMemoryChatTurnRepository(),
          chatEventRepository: _InMemoryChatEventRepository(),
          snapshotRepository: SessionContextSnapshotRepository(
            _NoopChatStorage(),
          ),
          chatStorage: _NoopChatStorage(),
          contextProjector: SessionContextProjector(),
          tokenBudgetService: SessionTokenBudgetService(),
          summaryService: SessionSummaryService(
            summaryGenerator: (_) async => 'summary',
          ),
          chatService: ChatService(llm: _NoopBaseLLM()),
        );

  @override
  Future<List<ChatMessage>> buildPlannerMessages({
    required int groupId,
    required int currentTurnId,
    required List<ChatEvent> currentTurnTranscript,
    required ChatConfig config,
  }) async {
    calls.add(
      _PlannerContextCall(
        groupId: groupId,
        currentTurnId: currentTurnId,
        currentTurnTranscript: List<ChatEvent>.from(currentTurnTranscript),
      ),
    );
    return [
      ChatMessage(
        text: 'ctx-call-${calls.length}',
        role: MessageRole.system,
        status: MessageStatus.completed,
      ),
    ];
  }

  @override
  Future<PlannerIteration> preparePlannerIteration({
    required int groupId,
    required int currentTurnId,
    required List<ChatEvent> currentTurnTranscript,
    required ChatConfig config,
    AgentLoopLimits limits = const AgentLoopLimits(),
  }) async {
    final messages = await buildPlannerMessages(
      groupId: groupId,
      currentTurnId: currentTurnId,
      currentTurnTranscript: currentTurnTranscript,
      config: config,
    );
    final carriers = messages
        .map(
          (message) => message.role == MessageRole.system
              ? SyntheticCarrier.system(message.text)
              : SyntheticCarrier.user(message.text),
        )
        .toList(growable: false);
    return (
      carriers: carriers,
      compaction: null,
      historyReminder: null,
      onRequestDispatched: null,
    );
  }
}

/// Forces a continuation immediately after the first successful lookup.
class _CompactAfterLookup extends _StubSessionContextService {
  bool compacted = false;

  @override
  Future<PlannerIteration> preparePlannerIteration({
    required int groupId,
    required int currentTurnId,
    required List<ChatEvent> currentTurnTranscript,
    required ChatConfig config,
    AgentLoopLimits limits = const AgentLoopLimits(),
  }) async {
    if (compacted ||
        currentTurnTranscript.lastOrNull?.eventType !=
            ChatEventType.toolResult) {
      return (
        carriers:
            SessionContextService.transcriptCarriers(currentTurnTranscript),
        compaction: null,
        historyReminder: null,
        onRequestDispatched: null,
      );
    }
    compacted = true;
    final boundary = currentTurnTranscript.last.id!;
    return (
      carriers: <PlannerContextCarrier>[],
      compaction: ActiveTurnCompactionApplyResult(
        snapshot: SessionContextSnapshot(
          groupId: groupId,
          summaryText: '已查到线路通行',
          coveredUntilTurnId: currentTurnId,
          coveredUntilEventId: boundary,
        ),
        coveredUntilTurnId: currentTurnId,
        coveredUntilEventId: boundary,
        continuationUserInput: currentTurnTranscript.first.content!,
        continuationUpdates: const [],
        didWriteBoundary: true,
      ),
      historyReminder: null,
      onRequestDispatched: null,
    );
  }
}

class _PlannerContextCall {
  final int groupId;
  final int currentTurnId;
  final List<ChatEvent> currentTurnTranscript;

  const _PlannerContextCall({
    required this.groupId,
    required this.currentTurnId,
    required this.currentTurnTranscript,
  });
}

class _NoopBaseLLM implements BaseLLM {
  @override
  Map<String, dynamic> get config => const {};

  @override
  String getModelName(ChatConfig config) => 'noop';

  @override
  Future<ModelTurnDecision?> planTurnDecision({
    required List<PlannerContextCarrier> carriers,
    required ChatTurnProviderStyle activeApiStyle,
    required bool currentTurnRunning,
    required ChatConfig config,
    required List<PlannerToolOption> availableTools,
    void Function(LlmRetryProgress progress)? onRetryScheduled,
  }) async =>
      null;

  @override
  Future<String> processWebpageContent({
    required String webpageContent,
    required String prompt,
  }) async =>
      '';

  @override
  Future<String> summarizeConversation(List<ChatMessage> messages) async => '';
}

class _NoopChatStorage implements ChatStorage {
  @override
  Future<int> insertOrReplaceArtifactRecord(ArtifactRecord record) async => 1;

  @override
  Future<ArtifactRecord?> getArtifactRecord({
    required int groupId,
    required String artifactId,
  }) async =>
      null;

  @override
  Future<ArtifactRecord?> getArtifactRecordByPath({
    required int groupId,
    required String sourcePath,
  }) async =>
      null;

  @override
  Future<List<ArtifactRecord>> listArtifactRecordsForGroup(int groupId) async =>
      const [];

  @override
  Future<void> updateArtifactRecord(ArtifactRecord record) async {}

  @override
  Future<void> deleteGroup(int groupId) => throw UnimplementedError();

  @override
  Future<void> deleteGroupMessages(int groupId) => throw UnimplementedError();

  @override
  Future<void> deleteMessage(int id) => throw UnimplementedError();

  @override
  Future<List<ChatEvent>> getEventsByGroup(int groupId) async => const [];

  @override
  Future<List<ChatEvent>> getEventsByTurn(int turnId) async => const [];

  @override
  Future<int> getNextEventSequence(int turnId) async => 1;

  @override
  Future<List<ChatGroup>> getAllGroups() => throw UnimplementedError();

  @override
  Future<int> getGroupMessageCount(int groupId) => throw UnimplementedError();

  @override
  Future<ChatGroup?> getLatestGroup() => throw UnimplementedError();

  @override
  Future<ChatGroup?> getGroupById(int id) async => ChatGroup(
        id: id,
        title: 'stub',
      );

  @override
  Future<int> insertSessionRuntimeConfig(SessionRuntimeConfig config) async =>
      1;

  @override
  Future<SessionRuntimeConfig?> getSessionRuntimeConfigByGroup(
    int groupId,
  ) async =>
      null;

  @override
  Future<void> updateSessionRuntimeConfig(SessionRuntimeConfig config) async {}

  @override
  Future<SessionContextSnapshot?> getLatestSessionContextSnapshotByGroup(
    int groupId,
  ) async =>
      null;

  @override
  Stream<ChatMessage> messagesForSearch(int groupId, {int? beforeMessageId}) =>
      const Stream.empty();

  @override
  Future<List<ChatMessage>> getMessagesByGroup(int groupId) async => const [];

  @override
  Future<List<ChatMessage>> getMessagesByGroupWithPagination({
    required int groupId,
    required int limit,
    required int offset,
  }) =>
      throw UnimplementedError();

  @override
  Future<ChatTurn?> getTurn(int id) async => null;

  @override
  Future<List<ChatTurn>> getTurnsByGroup(int groupId) async => const [];

  @override
  Future<ChatTurnStep?> getTurnStep(int id) async => null;

  @override
  Future<List<ChatTurnStep>> getTurnSteps(int turnId) async => const [];

  @override
  Future<int> insertEvent(ChatEvent event) => throw UnimplementedError();

  @override
  Future<int> insertGroup(ChatGroup group) => throw UnimplementedError();

  @override
  Future<int> insertMessage(ChatMessage message, int groupId) =>
      throw UnimplementedError();

  @override
  Future<void> insertMessageAttachments(
    int messageId,
    List<ChatAttachment> attachments,
  ) =>
      throw UnimplementedError();

  @override
  Future<List<ChatAttachment>> getMessageAttachments(int messageId) =>
      throw UnimplementedError();

  @override
  Future<int> insertSessionContextSnapshot(SessionContextSnapshot snapshot) =>
      throw UnimplementedError();

  @override
  Future<int> insertSessionRuntimeMarker(SessionRuntimeMarker marker) =>
      throw UnimplementedError();

  @override
  Future<int> insertTurn(ChatTurn turn) => throw UnimplementedError();

  @override
  Future<int> insertTurnStep(ChatTurnStep step) => throw UnimplementedError();

  @override
  Future<bool> testDatabaseConnection() async => true;

  @override
  Future<SessionRuntimeMarker?> getLatestSessionRuntimeMarkerByGroup(
    int groupId,
  ) async =>
      null;

  @override
  Future<void> updateGroupLastMessageTime(int groupId) =>
      throw UnimplementedError();

  @override
  Future<void> updateGroupWorkspaceId(int groupId, String? workspaceId) =>
      throw UnimplementedError();

  @override
  Future<void> updateGroupSystemPrompt(int groupId, String? systemPrompt) =>
      throw UnimplementedError();

  @override
  Future<void> updateGroupTitle(int groupId, String title,
          {bool isSummarized = true}) =>
      throw UnimplementedError();

  @override
  Future<void> updateMessage(int id, String newText) =>
      throw UnimplementedError();

  @override
  Future<void> updateMessageReasoning(int id, String? reasoningContent) =>
      throw UnimplementedError();

  @override
  Future<void> updateMessageStatus(int id, MessageStatus status) =>
      throw UnimplementedError();

  @override
  Future<void> updateSessionContextSnapshot(
    SessionContextSnapshot snapshot,
  ) =>
      throw UnimplementedError();

  @override
  Future<void> updateSessionRuntimeMarker(SessionRuntimeMarker marker) =>
      throw UnimplementedError();

  @override
  Future<void> updateStructuredMessage(
    int id, {
    required String text,
    required MessageStatus status,
    required contentType,
    String? payloadJson,
  }) =>
      throw UnimplementedError();

  @override
  Future<void> updateTurn(ChatTurn turn) => throw UnimplementedError();

  @override
  Future<void> updateTurnStep(ChatTurnStep step) => throw UnimplementedError();
}
