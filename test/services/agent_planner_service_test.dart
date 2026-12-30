import 'dart:async';

import 'package:ai_chat/models/agent/agent_loop_limits.dart';
import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/agent/model_tool_call.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/agent/planner_tool_option.dart';
import 'package:ai_chat/models/llm/base_llm.dart';
import 'package:ai_chat/models/llm/streaming_message_event.dart';
import 'package:ai_chat/models/tool/tool_access_snapshot.dart';
import 'package:ai_chat/models/tool/tool_argument_property.dart';
import 'package:ai_chat/models/tool/tool_argument_schema.dart';
import 'package:ai_chat/models/tool/tool_definition.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/agent_planner_service.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/prompt/prompt_builder_service.dart';
import 'package:ai_chat/services/prompt/prompt_catalog.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/services/prompt/prompt_stage.dart';
import 'package:ai_chat/services/tool_policy_service.dart';
import 'package:ai_chat/services/turn_delivery.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('AgentPlannerService', () {
    test('stop abandons a blocked planner and ignores late tool calls',
        () async {
      final llm = _BlockedPlannerLLM();
      final traces = <PlannerRequestTraceEvent>[];
      final events = <StreamingMessageEvent>[];
      final retries = <LlmRetryProgress>[];
      final service = AgentPlannerService(
        llm: llm,
        onPlannerRuntimeStream: events.add,
        onPlannerRequestTrace: traces.add,
        onPlannerRetryScheduled: retries.add,
      );
      final manager = AgentRunManager();
      final run = manager.start(
        groupId: 1,
        execute: (run) async {
          run.beginPlannerRequest();
          final decision = await service.planNextDecision(
            turn: _turn(),
            transcript: [_userEvent()],
            steps: const [],
            config: ChatConfig(systemPrompt: '', run: run),
            limits: const AgentLoopLimits(),
            carriers: const [],
            activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
            currentTurnRunning: true,
          );
          expect(decision, isNull);
          run.endPlannerRequest();
          return AgentRunOutcome.cancelled;
        },
      )!;
      await llm.started.future.timeout(const Duration(seconds: 3));
      try {
        expect(manager.cancel(run.runId), isTrue);
        expect(await run.done.timeout(const Duration(milliseconds: 500)),
            AgentRunOutcome.cancelled);
      } finally {
        llm.release.complete();
      }
      await pumpEventQueue();
      expect(retries, isEmpty);
      expect(events, isEmpty);
      expect(traces.map((trace) => trace.stage), [
        PlannerRequestTraceStage.requestStarted,
        PlannerRequestTraceStage.requestCompleted,
      ]);
      expect(traces.last.toolName, isNull);
    });

    test('history boundary is ephemeral and respects tool visibility', () async {
      const hint = 'Earlier history is outside the window.';
      final llm = _NativeDecisionLLM(
        decision: const ModelTurnDecision(
          toolCalls: [],
          assistantMessage: 'ok',
          providerState: {},
          isTerminal: true,
        ),
      );
      const carriers = [SyntheticCarrier.user('What was the original limit?')];
      for (final blocked in [true, false]) {
        final service = AgentPlannerService(
          llm: llm,
          toolPolicyService: _HistoryPolicy(blocked),
          availableTools: const [
            ToolDefinition(
              name: 'search_chat_history',
              title: 'History',
              descriptionForModel: 'Find missing history.',
            ),
          ],
        );
        await service.planNextDecision(
          turn: _turn(),
          transcript: [_userEvent()],
          steps: const [],
          config: ChatConfig(systemPrompt: ''),
          limits: const AgentLoopLimits(),
          carriers: carriers,
          activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
          currentTurnRunning: true,
          historyReminder: hint,
        );
        expect(llm.lastMessages.where((m) => m.text == hint),
            hasLength(blocked ? 0 : 1));
        expect(llm.lastCarriers[1], same(carriers.single));
        if (!blocked) {
          final reminder = llm.lastCarriers.last as SyntheticCarrier;
          expect(reminder.isRuntimeReminder, isTrue);
          expect(reminder.content, hint);
        }
        expect(llm.lastToolOptions, hasLength(blocked ? 0 : 1));
      }
    });

    test(
        'planNextDecision uses a minimal planner prompt instead of rendering tool policies',
        () async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final policyService = ToolPolicyService(
        repository: AppSettingsRepository(
          preferences,
          localDefaultsLoader: () async => null,
        ),
      );
      final llm = _NativeDecisionLLM(
        decision: const ModelTurnDecision(
          toolCalls: [],
          assistantMessage: 'ok',
          providerState: {},
          isTerminal: true,
        ),
      );
      final service = AgentPlannerService(
        llm: llm,
        promptBuilder: const PromptBuilderService(catalog: _StageProbe()),
        toolPolicyService: policyService,
        availableTools: const [
          ToolDefinition(
            name: 'web_search',
            title: '联网搜索',
            descriptionForModel: '当用户需要最新外部资料时使用。',
            argumentSchema: ToolArgumentSchema(
              properties: {
                'query': ToolArgumentProperty.string(description: '搜索词'),
              },
              required: ['query'],
            ),
          ),
          ToolDefinition(
            name: 'create_reminder',
            title: '创建提醒',
            descriptionForModel: '当用户明确要求提醒时使用。',
            argumentSchema: ToolArgumentSchema(
              properties: {
                'title': ToolArgumentProperty.string(description: '标题'),
              },
              required: ['title'],
            ),
            requiresConfirmation: true,
          ),
        ],
      );

      await service.planNextDecision(
        turn: _turn(),
        transcript: [_userEvent()],
        steps: const [],
        config: ChatConfig(
          systemPrompt: '',
          promptLocale: PromptLocale.chinese,
          userSystemPrompt: 'Include measurements in both units.',
        ),
        limits: const AgentLoopLimits(),
        carriers: const [
          SyntheticCarrier.user('继续完成方案'),
          SyntheticCarrier.toolResult(
            toolCallId: 'call_function_123',
            content: 'User answered AskUserQuestion:\n- 目标平台: Android',
          ),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
      );

      final prompt = llm.lastConfig!.systemPrompt;
      final systems = llm.lastCarriers.whereType<SyntheticCarrier>().where(
            (item) => item.role == SyntheticRole.system,
          );
      expect(systems, hasLength(1));
      expect(llm.lastCarriers.first, same(systems.single));
      expect(systems.single.content, prompt);
      expect(prompt, contains('[planner/chinese]'));
      // A tool result may be followed by either another call or a direct
      // answer. Both need the same user-facing guidance in the system prefix.
      expect('[communication/chinese]'.allMatches(systems.single.content),
          hasLength(1));
      expect('Include measurements in both units.'.allMatches(prompt),
          hasLength(1));
      // Tool descriptions belong to the available tools, not the system text.
      final reminder = llm.lastToolOptions!
          .singleWhere((option) => option.name == 'create_reminder');
      expect(reminder.description, '当用户明确要求提醒时使用。');
      expect(prompt, isNot(contains(reminder.description)));
    });

    test(
        'planNextDecision keeps execution policy separate from tool description',
        () async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final policyService = ToolPolicyService(
        repository: AppSettingsRepository(
          preferences,
          localDefaultsLoader: () async => null,
        ),
      );
      final llm = _NativeDecisionLLM(
        decision: const ModelTurnDecision(
          toolCalls: [],
          assistantMessage: 'ok',
          providerState: {},
          isTerminal: true,
        ),
      );
      final service = AgentPlannerService(
        llm: llm,
        toolPolicyService: policyService,
        availableTools: const [
          ToolDefinition(
            name: 'create_reminder',
            title: '创建提醒',
            descriptionForModel: '当用户明确要求提醒时使用。',
            argumentSchema: ToolArgumentSchema(
              properties: {
                'title': ToolArgumentProperty.string(description: '标题'),
              },
              required: ['title'],
            ),
            requiresConfirmation: true,
          ),
        ],
      );

      await service.planNextDecision(
        turn: _turn(),
        transcript: [_userEvent()],
        steps: const [],
        config: ChatConfig(systemPrompt: ''),
        limits: const AgentLoopLimits(),
        carriers: const [
          SyntheticCarrier.user('帮我回忆刚才聊到的数据库版本'),
          SyntheticCarrier.toolResult(
            toolCallId: 'call_web_1',
            content:
                'web_search query: MiniMax API\n1. MiniMax API Docs - https://example.com/minimax\nsnippet: The latest MiniMax API reference.',
          ),
          SyntheticCarrier.toolResult(
            toolCallId: 'call_ask_1',
            content: 'User answered AskUserQuestion:\n- Storage: SQLite',
          ),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
      );

      expect(llm.lastToolOptions, isNotNull);
      expect(llm.lastToolOptions!.single.description, '当用户明确要求提醒时使用。');
      expect(
          llm.lastToolOptions!.single.executionPolicy, 'require_confirmation');
    });

    test('planNextDecision hides generate_image without image capable model',
        () async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final policyService = ToolPolicyService(
        repository: AppSettingsRepository(
          preferences,
          localDefaultsLoader: () async => null,
        ),
      );
      final llm = _NativeDecisionLLM(
        decision: const ModelTurnDecision(
          toolCalls: [],
          assistantMessage: 'ok',
          providerState: {},
          isTerminal: true,
        ),
      );
      final service = AgentPlannerService(
        llm: llm,
        toolPolicyService: policyService,
        availableTools: const [
          ToolDefinition(
            name: 'generate_image',
            title: '生成图片',
            descriptionForModel: '生成图片',
            argumentSchema: ToolArgumentSchema(
              properties: {
                'prompt': ToolArgumentProperty.string(description: '提示词'),
              },
              required: ['prompt'],
            ),
          ),
          ToolDefinition(
            name: 'search_chat_history',
            title: '搜索聊天记录',
            descriptionForModel: '搜索聊天记录',
            argumentSchema: ToolArgumentSchema(
              properties: {
                'query': ToolArgumentProperty.string(description: '查询词'),
              },
              required: ['query'],
            ),
          ),
        ],
      );

      await service.planNextDecision(
        turn: _turn(userInput: '帮我生成一张图'),
        transcript: [_userEvent()],
        steps: const [],
        config: ChatConfig(systemPrompt: ''),
        limits: const AgentLoopLimits(),
        carriers: const [SyntheticCarrier.user('帮我生成一张图')],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
      );

      expect(llm.lastToolOptions, isNotNull);
      expect(
        llm.lastToolOptions!.map((tool) => tool.name),
        isNot(contains('generate_image')),
      );
    });

    test(
        'planNextDecision does not inject active skill runtime sections into prompt',
        () async {
      final llm = _NativeDecisionLLM(
        decision: const ModelTurnDecision(
          toolCalls: [],
          assistantMessage: 'ok',
          providerState: {},
          isTerminal: true,
        ),
      );
      final service = AgentPlannerService(
        llm: llm,
      );

      await service.planNextDecision(
        turn: _turn(userInput: 'Please help with Android edge-to-edge'),
        transcript: [_userEvent()],
        steps: const [],
        config: ChatConfig(systemPrompt: ''),
        limits: const AgentLoopLimits(),
        carriers: const [
          SyntheticCarrier.user('Please help with Android edge-to-edge')
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
      );

      final configured = const PromptBuilderService().buildSystemPrompt(
        stage: PromptStage.planner,
      );
      expect(llm.lastConfig?.systemPrompt, configured);
      expect(llm.lastCarriers.whereType<SyntheticCarrier>().last.content,
          'Please help with Android edge-to-edge');
    });

    test(
        'planNextDecision requires tool policy service when resolving visible tools',
        () async {
      final llm = _NativeDecisionLLM(
        decision: const ModelTurnDecision(
          toolCalls: [],
          assistantMessage: 'ok',
          providerState: {},
          isTerminal: true,
        ),
      );
      final service = AgentPlannerService(
        llm: llm,
        availableTools: const [
          ToolDefinition(
            name: 'create_reminder',
            title: '创建提醒',
            descriptionForModel: '当用户明确要求提醒时使用。',
            argumentSchema: ToolArgumentSchema(
              properties: {
                'title': ToolArgumentProperty.string(description: '标题'),
              },
              required: ['title'],
            ),
            requiresConfirmation: true,
          ),
        ],
      );

      await expectLater(
        () => service.planNextDecision(
          turn: _turn(),
          transcript: [_userEvent()],
          steps: const [],
          config: ChatConfig(systemPrompt: ''),
          limits: const AgentLoopLimits(),
          carriers: const [],
          activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
          currentTurnRunning: false,
        ),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('toolPolicyService is required'),
          ),
        ),
      );
    });

    test(
        'planNextDecision returns unsupported-tool failure for invisible tools',
        () async {
      final service = AgentPlannerService(
        llm: _NativeDecisionLLM(
          decision: const ModelTurnDecision(
            toolCalls: [
              ModelToolCall(
                toolName: 'search_news',
                arguments: {'query': 'OpenAI 最新新闻'},
                sequence: 0,
              ),
            ],
            assistantMessage: null,
            providerState: {},
            isTerminal: false,
          ),
        ),
      );

      final result = await service.planNextDecision(
        turn: _turn(),
        transcript: [_userEvent()],
        steps: const [],
        config: ChatConfig(systemPrompt: ''),
        limits: const AgentLoopLimits(),
        carriers: const [SyntheticCarrier.user('帮我回忆刚才聊到的数据库版本')],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
      );

      expect(result, isNotNull);
      expect(result!.toolCalls, isEmpty);
      expect(result.assistantMessage, contains('暂时无法规划'));
      expect(result.diagnosticCode, 'planner_unsupported_tool');
    });

    test(
        'falls back to respond with request failure diagnostic when planner throws',
        () async {
      final service = AgentPlannerService(llm: _ThrowingNativePlannerLLM());

      final result = await service.planNextDecision(
        turn: _turn(),
        transcript: [_userEvent()],
        steps: const [],
        config: ChatConfig(systemPrompt: ''),
        limits: const AgentLoopLimits(),
        carriers: const [SyntheticCarrier.user('帮我回忆刚才聊到的数据库版本')],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
      );

      expect(result, isNotNull);
      expect(result!.assistantMessage, contains('当前模型请求失败'));
      expect(result.assistantMessage, contains('native planner unavailable'));
      expect(result.diagnosticCode, 'planner_request_failed');
    });

    test('planner reports output truncation without proposing a tool',
        () async {
      final llm = _ThrowingNativePlannerLLM(
        const PlannerOutputTruncatedException(),
      );
      final decision = await AgentPlannerService(llm: llm).planNextDecision(
        turn: _turn(),
        transcript: [_userEvent()],
        steps: const [],
        config: ChatConfig(systemPrompt: ''),
        limits: const AgentLoopLimits(),
        carriers: const [SyntheticCarrier.user('查历史记录')],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
      );

      expect(decision, isNotNull);
      expect(decision!.diagnosticCode,
          PlannerOutputTruncatedException.diagnosticCode);
      expect(decision.assistantMessage, contains('长度上限'));
      expect(decision.toolCalls, isEmpty);
      expect(decision.providerState, isEmpty);
      expect(decision.isTerminal, isTrue);
      expect(llm.nativeAttempts, 1);
    });

    test(
        'planner messages keep minimal instructions separate from turn summary',
        () async {
      final llm = _NativeDecisionLLM(
        decision: const ModelTurnDecision(
          toolCalls: [],
          assistantMessage: 'ok',
          providerState: {},
          isTerminal: true,
        ),
      );
      final service = AgentPlannerService(
        llm: llm,
        toolPolicyService: await _createToolPolicyService(),
        availableTools: const [
          ToolDefinition(
            name: 'search_chat_history',
            title: '搜索聊天记录',
            descriptionForModel: '当用户要求从历史记录找结论时使用。',
            argumentSchema: ToolArgumentSchema(
              properties: {
                'query': ToolArgumentProperty.string(description: '查询词'),
              },
              required: ['query'],
            ),
          ),
        ],
      );

      await service.planNextDecision(
        turn: ChatTurn(
          id: 1,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '帮我总结网页',
        ),
        transcript: [
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 1,
            eventType: ChatEventType.assistantToolCall,
            role: MessageRole.assistant,
            content: '准备执行工具：web_search',
            payloadJson: {
              'toolName': 'web_search',
              'arguments': {'query': 'Anthropic latest'},
            },
          ),
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 2,
            eventType: ChatEventType.toolResult,
            role: MessageRole.system,
            content: '已读取网页正文',
          ),
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 3,
            eventType: ChatEventType.toolError,
            role: MessageRole.system,
            content: '读取失败',
            status: 'network_error',
          ),
        ],
        steps: const [],
        config: ChatConfig(systemPrompt: ''),
        limits: const AgentLoopLimits(),
        carriers: const [
          SyntheticCarrier.user('帮我总结网页'),
          SyntheticCarrier.toolResult(
            toolCallId: 'call_web_1',
            content: '已读取网页正文',
          ),
          SyntheticCarrier.toolResult(
            toolCallId: 'call_web_2',
            content: '读取失败',
          ),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
      );

      // Two tool outcomes must remain distinct from the reusable stage rules.
      final prompt = llm.lastConfig!.systemPrompt;
      expect(prompt, contains(const PromptCatalog()
          .stageDelta(PromptStage.planner, PromptLocale.english).trim()));
      final results = llm.lastCarriers.whereType<SyntheticCarrier>().where(
            (item) => item.role == SyntheticRole.toolResult,
          );
      expect(results.map((item) => (item.toolCallId, item.content)), [
        ('call_web_1', '已读取网页正文'),
        ('call_web_2', '读取失败'),
      ]);
      for (final result in results) {
        expect(prompt, isNot(contains(result.content)));
      }
    });

    test('planNextDecision projects ask-user transcript into chat-safe roles',
        () async {
      final llm = _NativeDecisionLLM(
        decision: const ModelTurnDecision(
          toolCalls: [],
          assistantMessage: 'ok',
          providerState: {},
          isTerminal: true,
        ),
      );
      final service = AgentPlannerService(
        llm: llm,
        toolPolicyService: await _createToolPolicyService(),
        availableTools: const [
          ToolDefinition(
            name: 'ask_user_question',
            title: '向用户提问',
            descriptionForModel: '当必须补充关键信息时使用。',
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
      );

      await service.planNextDecision(
        turn: ChatTurn(
          id: 1,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '帮我确认应该用什么本地存储',
          providerStyle: ChatTurnProviderStyle.openaiChatCompletions,
        ),
        transcript: [
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 1,
            eventType: ChatEventType.userMessage,
            role: MessageRole.user,
            content: '帮我确认应该用什么本地存储',
          ),
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 2,
            eventType: ChatEventType.assistantPlannerMessage,
            role: MessageRole.assistant,
            content: '<think>我先补充询问用户的偏好</think>',
          ),
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 3,
            eventType: ChatEventType.turnStatus,
            role: MessageRole.system,
            content: 'planner_action_call_tools:ask_user_question',
          ),
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 4,
            eventType: ChatEventType.assistantQuestionPrompt,
            role: MessageRole.assistant,
            content: '你更偏向 SQLite 还是 ObjectBox？',
          ),
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 5,
            eventType: ChatEventType.userInteractionResult,
            role: MessageRole.system,
            content: 'User answered AskUserQuestion:\n- Storage: SQLite',
          ),
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 6,
            eventType: ChatEventType.toolResult,
            role: MessageRole.system,
            content: '已记录用户偏好：SQLite',
          ),
        ],
        steps: const [],
        config: ChatConfig(systemPrompt: ''),
        limits: const AgentLoopLimits(),
        carriers: const [
          SyntheticCarrier.user('帮我确认应该用什么本地存储'),
          RawAssistantCarrier(
            apiStyle: ChatTurnProviderStyle.openaiChatCompletions,
            rawJson: {'content': '<think>我先补充询问用户的偏好</think>'},
          ),
          RawAssistantCarrier(
            apiStyle: ChatTurnProviderStyle.openaiChatCompletions,
            rawJson: {'content': '你更偏向 SQLite 还是 ObjectBox？'},
          ),
          SyntheticCarrier.toolResult(
            toolCallId: 'call_ask_1',
            content: 'User answered AskUserQuestion:\n- Storage: SQLite',
          ),
          RawAssistantCarrier(
            apiStyle: ChatTurnProviderStyle.openaiChatCompletions,
            rawJson: {'content': '已记录用户偏好：SQLite'},
          ),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
      );

      expect(
        llm.lastMessages.skip(1)
            .map((message) => '${message.role.name}:${message.text}'),
        [
          'user:帮我确认应该用什么本地存储',
          'assistant:<think>我先补充询问用户的偏好</think>',
          'assistant:你更偏向 SQLite 还是 ObjectBox？',
          'user:User answered AskUserQuestion:\n- Storage: SQLite',
          'assistant:已记录用户偏好：SQLite',
        ],
      );
    });

    test(
        'planNextDecision uses tool-provided model context text for transcript',
        () async {
      final llm = _NativeDecisionLLM(
        decision: const ModelTurnDecision(
          toolCalls: [],
          assistantMessage: 'ok',
          providerState: {},
          isTerminal: true,
        ),
      );
      final service = AgentPlannerService(llm: llm);

      await service.planNextDecision(
        turn: ChatTurn(
          id: 1,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '继续处理文件',
        ),
        transcript: [
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 1,
            eventType: ChatEventType.toolResult,
            role: MessageRole.system,
            content: '已编辑文件：my_hobbies.md',
            payloadJson: const {
              'toolName': 'Edit',
              'status': 'success',
              'summary': '已编辑文件：my_hobbies.md',
              'data': {
                'filePath': 'agent/my_hobbies.md',
                'message': '已编辑文件：agent/my_hobbies.md',
              },
            },
          ),
        ],
        steps: const [],
        config: ChatConfig(systemPrompt: ''),
        limits: const AgentLoopLimits(),
        carriers: const [
          SyntheticCarrier.toolResult(
            toolCallId: 'edit_call_1',
            content:
                'Edit path: agent/my_hobbies.md\n已编辑文件：agent/my_hobbies.md',
          ),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
      );

      expect(
        llm.lastMessages.skip(1).single.text,
        'Edit path: agent/my_hobbies.md\n已编辑文件：agent/my_hobbies.md',
      );
    });

    test('planNextDecision sends ledger summary and filters unsupported tools',
        () async {
      final llm = _NativeDecisionLLM(
        decision: const ModelTurnDecision(
          toolCalls: [
            ModelToolCall(
              providerCallId: 'call_1',
              toolName: 'search_chat_history',
              arguments: {'query': '数据库版本'},
              sequence: 1,
            ),
            ModelToolCall(
              providerCallId: 'call_2',
              toolName: 'unsupported_tool',
              arguments: {'foo': 'bar'},
              sequence: 2,
            ),
          ],
          assistantMessage: null,
          providerState: {'response_id': 'resp_123'},
          isTerminal: false,
        ),
      );
      final service = AgentPlannerService(
        llm: llm,
        toolPolicyService: await _createToolPolicyService(),
        availableTools: const [
          ToolDefinition(
            name: 'search_chat_history',
            title: '搜索聊天记录',
            descriptionForModel: '当用户要求从历史记录找结论时使用。',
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
            descriptionForModel: '当用户明确要求创建本地文件或整文件覆盖时使用。',
            argumentSchema: ToolArgumentSchema(
              properties: {
                'file_path': ToolArgumentProperty.string(description: '文件路径'),
                'content': ToolArgumentProperty.string(description: '正文'),
              },
              required: ['file_path', 'content'],
            ),
          ),
        ],
      );

      final decision = await service.planNextDecision(
        turn: ChatTurn(
          id: 1,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '帮我确认数据库版本',
        ),
        transcript: [
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 1,
            eventType: ChatEventType.userMessage,
            role: MessageRole.user,
            content: '帮我确认数据库版本',
          ),
        ],
        steps: [
          ChatTurnStep(
            id: 1,
            turnId: 1,
            stepIndex: 1,
            toolName: 'search_chat_history',
            toolArgsJson: const {'query': '数据库版本'},
            status: ChatTurnStepStatus.completed,
            resultSummary: '已执行：搜索历史记录',
            resultJson: const {
              'query': '数据库版本',
              'matchCount': 1,
              'matches': [
                {
                  'text': '数据库版本是 7',
                  'role': 'assistant',
                },
              ],
            },
          ),
        ],
        config: ChatConfig(systemPrompt: ''),
        limits: const AgentLoopLimits(),
        carriers: const [
          SyntheticCarrier.user('帮我确认数据库版本'),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
      );

      expect(decision, isNotNull);
      expect(decision!.toolCalls, hasLength(1));
      expect(decision.toolCalls.single.toolName, 'search_chat_history');
      expect(decision.toolCalls.single.arguments, {'query': '数据库版本'});
      expect(decision.diagnosticCode, isNull);
      expect(decision.isTerminal, isFalse);
      expect(llm.lastToolOptions, isNotNull);
      expect(llm.lastMessages.skip(1).single.text, contains('帮我确认数据库版本'));
    });

    test('planNextDecision preserves visible reasoning on tool decisions',
        () async {
      final llm = _NativeDecisionLLM(
        decision: const ModelTurnDecision(
          toolCalls: [
            ModelToolCall(
              toolName: 'search_chat_history',
              arguments: {'query': '数据库版本'},
              sequence: 0,
            ),
          ],
          assistantMessage: '我先查一下记录。',
          visibleReasoning: '先检查历史结果，再决定是否继续搜索。',
          providerState: {'response_id': 'resp_reasoning'},
          isTerminal: false,
        ),
      );
      final service = AgentPlannerService(
        llm: llm,
        toolPolicyService: await _createToolPolicyService(),
        availableTools: const [
          ToolDefinition(
            name: 'search_chat_history',
            title: '搜索聊天记录',
            descriptionForModel: '当用户要求从历史记录找结论时使用。',
            argumentSchema: ToolArgumentSchema(
              properties: {
                'query': ToolArgumentProperty.string(description: '查询词'),
              },
              required: ['query'],
            ),
          ),
        ],
      );

      final decision = await service.planNextDecision(
        turn: _turn(),
        transcript: [_userEvent()],
        steps: const [],
        config: ChatConfig(systemPrompt: ''),
        limits: const AgentLoopLimits(),
        carriers: const [
          SyntheticCarrier.user('继续完成方案'),
          SyntheticCarrier.toolResult(
            toolCallId: 'call_function_123',
            content: 'User answered AskUserQuestion:\n- 目标平台: Android',
          ),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
      );

      expect(decision, isNotNull);
      expect(decision!.toolCalls, hasLength(1));
      expect(decision.visibleReasoning, '先检查历史结果，再决定是否继续搜索。');
      expect(decision.assistantMessage, '我先查一下记录。');
    });

    test('planNextDecision projects append-only transcript directly to llm',
        () async {
      final llm = _NativeDecisionLLM(
        decision: const ModelTurnDecision(
          toolCalls: [],
          assistantMessage: '继续处理',
          providerState: {},
          isTerminal: true,
        ),
      );
      final service = AgentPlannerService(
        llm: llm,
        toolPolicyService: await _createToolPolicyService(),
        availableTools: const [
          ToolDefinition(
            name: 'web_search',
            title: '联网搜索',
            descriptionForModel: '当用户需要最新外部资料时使用。',
            argumentSchema: ToolArgumentSchema(
              properties: {
                'query': ToolArgumentProperty.string(description: '查询词'),
              },
              required: ['query'],
            ),
          ),
        ],
      );

      await service.planNextDecision(
        turn: ChatTurn(
          id: 2,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '继续完成联网搜索结论',
          providerStyle: ChatTurnProviderStyle.openaiResponses,
          providerStateJson: const {'response_id': 'resp_prev'},
        ),
        transcript: [
          _userEvent(),
          ChatEvent(
            turnId: 2,
            groupId: 1,
            sequence: 2,
            eventType: ChatEventType.assistantToolCall,
            role: MessageRole.assistant,
            content: '准备执行工具：联网搜索',
            payloadJson: const {
              'toolName': 'web_search',
              'arguments': {'query': 'MiniMax API'},
              'providerCallId': 'call_web_1',
            },
          ),
          ChatEvent(
            turnId: 2,
            groupId: 1,
            sequence: 3,
            eventType: ChatEventType.toolResult,
            role: MessageRole.system,
            content: '已完成联网搜索',
            payloadJson: const {
              'summary': '已完成联网搜索',
              'toolName': 'web_search',
              'providerCallId': 'call_web_1',
              'status': 'success',
              'data': {
                'query': 'MiniMax API',
                'results': [
                  {
                    'title': 'MiniMax API Docs',
                    'url': 'https://example.com/minimax',
                    'snippet': 'The latest MiniMax API reference.',
                  },
                ],
              },
            },
          ),
          ChatEvent(
            turnId: 2,
            groupId: 1,
            sequence: 4,
            eventType: ChatEventType.userInteractionResult,
            role: MessageRole.system,
            content: 'User answered AskUserQuestion:\n- Storage: SQLite',
            payloadJson: const {
              'answersByQuestionId': {'storage': 'SQLite'},
              'providerCallId': 'call_ask_1',
            },
          ),
        ],
        steps: const [],
        config: ChatConfig(systemPrompt: ''),
        limits: const AgentLoopLimits(),
        carriers: const [
          SyntheticCarrier.user('帮我回忆刚才聊到的数据库版本'),
          SyntheticCarrier.toolResult(
            toolCallId: 'call_web_1',
            content:
                'web_search query: MiniMax API\n1. MiniMax API Docs - https://example.com/minimax\nsnippet: The latest MiniMax API reference.',
          ),
          SyntheticCarrier.toolResult(
            toolCallId: 'call_ask_1',
            content: 'User answered AskUserQuestion:\n- Storage: SQLite',
          ),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
      );

      expect(
        llm.lastMessages.map((message) => message.text).toList(),
        containsAll([
          '帮我回忆刚才聊到的数据库版本',
          'User answered AskUserQuestion:\n- Storage: SQLite',
        ]),
      );
      expect(
        llm.lastMessages.map((message) => message.text).join('\n'),
        contains('web_search query: MiniMax API'),
      );
      expect(
        llm.lastMessages.map((message) => message.text).join('\n'),
        contains('https://example.com/minimax'),
      );
    });

    test(
        'planNextDecision returns terminal planner failure when native planner returns null',
        () async {
      final llm = _NativeNullPlannerLLM();
      final service = AgentPlannerService(
        llm: llm,
        toolPolicyService: await _createToolPolicyService(),
        availableTools: const [
          ToolDefinition(
            name: 'search_chat_history',
            title: '搜索聊天记录',
            descriptionForModel: '当用户要求从历史记录找结论时使用。',
            argumentSchema: ToolArgumentSchema(
              properties: {
                'query': ToolArgumentProperty.string(description: '查询词'),
              },
              required: ['query'],
            ),
          ),
        ],
      );

      final decision = await service.planNextDecision(
        turn: _turn(),
        transcript: [_userEvent()],
        steps: const [],
        config: ChatConfig(systemPrompt: ''),
        limits: const AgentLoopLimits(),
        carriers: const [
          SyntheticCarrier.user('帮我回忆刚才聊到的数据库版本'),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
      );

      expect(decision, isNotNull);
      expect(decision!.toolCalls, isEmpty);
      expect(decision.assistantMessage, contains('模型请求失败'));
      expect(decision.diagnosticCode, 'planner_request_failed');
      expect(decision.isTerminal, isTrue);
      expect(llm.nativeAttempts, 1);
    });

    test(
        'planNextDecision returns terminal planner failure when native planner throws',
        () async {
      final llm = _ThrowingNativePlannerLLM();
      final service = AgentPlannerService(
        llm: llm,
        toolPolicyService: await _createToolPolicyService(),
        availableTools: const [
          ToolDefinition(
            name: 'search_chat_history',
            title: '搜索聊天记录',
            descriptionForModel: '当用户要求从历史记录找结论时使用。',
            argumentSchema: ToolArgumentSchema(
              properties: {
                'query': ToolArgumentProperty.string(description: '查询词'),
              },
              required: ['query'],
            ),
          ),
        ],
      );

      final decision = await service.planNextDecision(
        turn: _turn(),
        transcript: [_userEvent()],
        steps: const [],
        config: ChatConfig(systemPrompt: ''),
        limits: const AgentLoopLimits(),
        carriers: const [
          SyntheticCarrier.user('帮我回忆刚才聊到的数据库版本'),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
      );

      expect(decision, isNotNull);
      expect(decision!.toolCalls, isEmpty);
      expect(decision.assistantMessage, contains('当前模型请求失败'));
      expect(decision.assistantMessage, contains('native planner unavailable'));
      expect(decision.diagnosticCode, 'planner_request_failed');
      expect(decision.isTerminal, isTrue);
      expect(llm.nativeAttempts, 1);
    });

    test('planNextDecision does not fall back to a static tool allowlist',
        () async {
      final llm = _NativeDecisionLLM(
        decision: const ModelTurnDecision(
          toolCalls: [
            ModelToolCall(
              toolName: 'search_chat_history',
              arguments: {'query': '数据库版本'},
              sequence: 1,
            ),
          ],
          assistantMessage: null,
          providerState: {},
          isTerminal: false,
        ),
      );
      final service = AgentPlannerService(
        llm: llm,
        toolPolicyService: await _createToolPolicyService(),
        availableTools: const [],
      );

      final decision = await service.planNextDecision(
        turn: _turn(),
        transcript: [_userEvent()],
        steps: const [],
        config: ChatConfig(systemPrompt: ''),
        limits: const AgentLoopLimits(),
        carriers: const [
          SyntheticCarrier.user('帮我制作一个精美的HTML介绍中国各地美食从夯到拉的排序'),
          SyntheticCarrier.toolResult(
            toolCallId: 'call_function_ujx5ah3p2ec4_1',
            content: 'User answered AskUserQuestion:\n- 排序方式: 按地区（由南到北）',
          ),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
      );

      expect(decision, isNotNull);
      expect(decision!.toolCalls, isEmpty);
      expect(decision.diagnosticCode, 'planner_unsupported_tool');
      expect(decision.isTerminal, isTrue);
    });

    test('planNextDecision only accepts tools from the visible tool set',
        () async {
      final llm = _NativeDecisionLLM(
        decision: const ModelTurnDecision(
          toolCalls: [
            ModelToolCall(
              toolName: 'Write',
              arguments: {
                'file_path': 'notes/db-version.md',
                'content': '数据库版本是 7',
              },
              sequence: 1,
            ),
          ],
          assistantMessage: null,
          providerState: {},
          isTerminal: false,
        ),
      );
      final service = AgentPlannerService(
        llm: llm,
        toolPolicyService: await _createToolPolicyService(),
        availableTools: const [
          ToolDefinition(
            name: 'search_chat_history',
            title: '搜索聊天记录',
            descriptionForModel: '当用户要求从历史记录找结论时使用。',
            argumentSchema: ToolArgumentSchema(
              properties: {
                'query': ToolArgumentProperty.string(description: '查询词'),
              },
              required: ['query'],
            ),
          ),
        ],
      );

      final decision = await service.planNextDecision(
        turn: _turn(),
        transcript: [_userEvent()],
        steps: const [],
        config: ChatConfig(systemPrompt: ''),
        limits: const AgentLoopLimits(),
        carriers: const [
          SyntheticCarrier.user('继续完成方案'),
          SyntheticCarrier.toolResult(
            toolCallId: 'call_function_123',
            content: 'User answered AskUserQuestion:\n- 目标平台: Android',
          ),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
      );

      expect(decision, isNotNull);
      expect(decision!.toolCalls, isEmpty);
      expect(decision.diagnosticCode, 'planner_unsupported_tool');
      expect(decision.isTerminal, isTrue);
    });

    test(
        'planNextDecision allows duplicate tool calls already completed in the same turn',
        () async {
      final llm = _NativeDecisionLLM(
        decision: const ModelTurnDecision(
          toolCalls: [
            ModelToolCall(
              toolName: 'search_chat_history',
              arguments: {'query': 'agent loop', 'maxResults': 5},
              sequence: 1,
            ),
          ],
          assistantMessage: null,
          providerState: {},
          isTerminal: false,
        ),
      );
      final service = AgentPlannerService(
        llm: llm,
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
      );

      final decision = await service.planNextDecision(
        turn: ChatTurn(
          id: 1,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '继续查 agent loop',
        ),
        transcript: [_userEvent()],
        steps: [
          ChatTurnStep(
            id: 1,
            turnId: 1,
            stepIndex: 1,
            toolName: 'search_chat_history',
            toolArgsJson: const {'maxResults': 5, 'query': 'agent loop'},
            status: ChatTurnStepStatus.completed,
            resultSummary: '已执行：搜索历史记录',
            resultJson: const {
              'query': 'agent loop',
              'matchCount': 1,
            },
          ),
        ],
        config: ChatConfig(systemPrompt: ''),
        limits: const AgentLoopLimits(),
        carriers: const [],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
      );

      expect(decision, isNotNull);
      expect(decision!.toolCalls, hasLength(1));
      expect(decision.toolCalls.single.toolName, 'search_chat_history');
      expect(decision.toolCalls.single.arguments, {
        'query': 'agent loop',
        'maxResults': 5,
      });
      expect(decision.diagnosticCode, isNull);
      expect(decision.isTerminal, isFalse);
    });

    test(
        'planNextDecision preserves assistant text when previous steps used the same tool call',
        () async {
      final llm = _NativeDecisionLLM(
        decision: const ModelTurnDecision(
          toolCalls: [
            ModelToolCall(
              toolName: 'search_chat_history',
              arguments: {'query': 'agent loop', 'maxResults': 5},
              sequence: 0,
            ),
          ],
          assistantMessage: '我先基于现有结果整理一下。',
          providerState: {'response_id': 'resp_keep_text'},
          isTerminal: false,
        ),
      );
      final service = AgentPlannerService(
        llm: llm,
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
      );

      final decision = await service.planNextDecision(
        turn: ChatTurn(
          id: 1,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '继续查 agent loop',
        ),
        transcript: [_userEvent()],
        steps: [
          ChatTurnStep(
            id: 3,
            turnId: 1,
            stepIndex: 1,
            toolName: 'search_chat_history',
            toolArgsJson: {'query': 'agent loop', 'maxResults': 5},
            status: ChatTurnStepStatus.completed,
            resultSummary: '已经找到两条记录',
          ),
        ],
        config: ChatConfig(systemPrompt: ''),
        limits: const AgentLoopLimits(),
        carriers: const [],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
      );

      expect(decision, isNotNull);
      expect(decision!.toolCalls, hasLength(1));
      expect(decision.toolCalls.single.toolName, 'search_chat_history');
      expect(decision.assistantMessage, '我先基于现有结果整理一下。');
      expect(
        decision.providerState,
        containsPair('response_id', 'resp_keep_text'),
      );
      expect(decision.isTerminal, isFalse);
    });

    test(
        'planNextDecision filters duplicate tool calls within the same planner decision',
        () async {
      final llm = _NativeDecisionLLM(
        decision: const ModelTurnDecision(
          toolCalls: [
            ModelToolCall(
              toolName: 'Read',
              arguments: {
                'file_path': 'docs/spec.md',
                'offset': 0,
                'limit': 200
              },
              sequence: 0,
            ),
            ModelToolCall(
              toolName: 'Read',
              arguments: {
                'limit': 200,
                'offset': 0,
                'file_path': 'docs/spec.md'
              },
              sequence: 1,
            ),
          ],
          assistantMessage: '我先读取规格说明。',
          providerState: {},
          isTerminal: false,
        ),
      );
      final service = AgentPlannerService(
        llm: llm,
        toolPolicyService: await _createToolPolicyService(),
        availableTools: const [
          ToolDefinition(
            name: 'Read',
            title: '读取文件',
            descriptionForModel: '当已经知道文件路径并需要查看内容时使用。',
            argumentSchema: ToolArgumentSchema(
              properties: {
                'file_path': ToolArgumentProperty.string(description: '路径'),
                'offset': ToolArgumentProperty.integer(description: '起始行'),
                'limit': ToolArgumentProperty.integer(description: '行数'),
              },
              required: ['file_path'],
            ),
          ),
        ],
      );

      final decision = await service.planNextDecision(
        turn: ChatTurn(
          id: 1,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '读一下 docs/spec.md',
        ),
        transcript: [_userEvent()],
        steps: const [],
        config: ChatConfig(systemPrompt: ''),
        limits: const AgentLoopLimits(),
        carriers: const [
          SyntheticCarrier.user('帮我制作一个精美的HTML介绍中国各地美食从夯到拉的排序'),
          SyntheticCarrier.toolResult(
            toolCallId: 'call_function_ujx5ah3p2ec4_1',
            content: 'User answered AskUserQuestion:\n- 排序方式: 按地区（由南到北）',
          ),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
      );

      expect(decision, isNotNull);
      expect(decision!.toolCalls, hasLength(1));
      expect(decision.toolCalls.single.toolName, 'Read');
      expect(decision.toolCalls.single.arguments, {
        'file_path': 'docs/spec.md',
        'offset': 0,
        'limit': 200,
      });
      expect(decision.assistantMessage, '我先读取规格说明。');
      expect(decision.isTerminal, isFalse);
    });

    group('output-only delivery', () {
      Future<ModelTurnDecision> plan(List<ModelToolCall> calls) async {
        final input = ModelTurnDecision(
          toolCalls: calls,
          assistantMessage: '正在准备',
          providerState: const {'response_id': 'resp_a'},
          isTerminal: false,
        );
        final service = AgentPlannerService(
          llm: _NativeDecisionLLM(decision: input),
          toolPolicyService: _AllowPlannerTools(),
          availableTools: const [
            ToolDefinition(name: 'generate_image'),
            ToolDefinition(name: 'create_visualization'),
            ToolDefinition(name: 'create_application'),
            ToolDefinition(name: 'other'),
          ],
        );
        final decision = await service.planNextDecision(
          turn: _turn(),
          transcript: [_userEvent()],
          steps: const [],
          config: ChatConfig(systemPrompt: ''),
          limits: const AgentLoopLimits(),
          carriers: const [],
          activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
          currentTurnRunning: false,
        );
        expect(decision!.providerState, same(input.providerState));
        expect(decision.assistantMessage, input.assistantMessage);
        expect(decision.isTerminal, isFalse);
        return decision;
      }

      const image = ModelToolCall(
        toolName: 'generate_image',
        providerCallId: 'first',
        arguments: {'prompt': 'river'},
        sequence: 0,
      );
      const lastImage = ModelToolCall(
        toolName: 'generate_image',
        providerCallId: 'second',
        arguments: {'final_delivery': true, 'prompt': 'river'},
        sequence: 1,
      );
      const chart = ModelToolCall(
        toolName: 'create_visualization',
        providerCallId: 'third',
        arguments: {'id': 'chart', 'source': '<svg/>', 'final_delivery': true},
        sequence: 2,
      );

      test('delivery metadata alone cannot cause a second generation',
          () async {
        final decision = await plan([image, lastImage]);
        expect(decision.toolCalls.single, same(image));
        expect(decision.skippedToolCalls.single,
            (call: lastImage, reason: 'duplicate_tool_call'));
        expect(TurnDelivery.requested(decision.toolCalls), isFalse);
      });

      test('unexpected delivery metadata cannot duplicate application creation',
          () async {
        const original = ModelToolCall(
          toolName: 'create_application',
          providerCallId: 'app',
          arguments: {'id': 'counter', 'source': '<p>0</p>'},
          sequence: 0,
        );
        final duplicate = ModelToolCall(
          toolName: original.toolName,
          providerCallId: 'app-duplicate',
          arguments: {...original.arguments, 'final_delivery': true},
          sequence: 1,
        );
        final decision = await plan([original, duplicate]);
        expect(decision.toolCalls.single, same(original));
        expect(decision.skippedToolCalls.single,
            (call: duplicate, reason: 'duplicate_tool_call'));
      });

      test('skipped results are unique and never shadow retained IDs',
          () async {
        ModelToolCall missing(String? id) => ModelToolCall(
              toolName: 'unavailable',
              providerCallId: id,
              arguments: const {},
              sequence: 0,
            );
        final decision = await plan([
          missing('first'),
          image,
          missing('first'),
          missing(null),
          missing(' '),
          missing('other'),
          missing(' other '),
        ]);
        expect(decision.toolCalls.single, same(image));
        final skipped = decision.skippedToolCalls.single;
        expect(skipped.call.providerCallId, 'other');
        expect(skipped.reason, 'unsupported_tool');
      });

      test('a dropped duplicate invalidates delivery on a later call',
          () async {
        final decision = await plan([image, lastImage, chart]);
        expect(decision.toolCalls.map((c) => c.providerCallId),
            ['first', 'third']);
        expect(decision.toolCalls.last.sequence, chart.sequence);
        expect(decision.toolCalls.last.arguments,
            {'id': 'chart', 'source': '<svg/>'});
        expect(TurnDelivery.requested(decision.toolCalls), isFalse);
        expect(chart.arguments['final_delivery'], isTrue);
      });

      test('explicit false and true refer to one artifact operation', () async {
        final decision = await plan(const [
          ModelToolCall(
            toolName: 'create_visualization',
            providerCallId: 'previous',
            arguments: {
              'final_delivery': false,
              'source': '<svg/>',
              'id': 'chart',
            },
            sequence: 0,
          ),
          chart,
        ]);
        expect(decision.toolCalls.single.providerCallId, 'previous');
        expect(TurnDelivery.requested(decision.toolCalls), isFalse);
      });

      test('stripping an unavailable call invalidates delivery', () async {
        final decision = await plan(const [
          ModelToolCall(toolName: 'unavailable', arguments: {}, sequence: 0),
          lastImage,
        ]);
        expect(decision.toolCalls.single.arguments, image.arguments);
        expect(TurnDelivery.requested(decision.toolCalls), isFalse);
      });

      test('valid distinct calls retain the delivery choice', () async {
        final decision = await plan([image, chart]);
        expect(decision.toolCalls, [image, chart]);
        expect(TurnDelivery.requested(decision.toolCalls), isTrue);
      });

      test('other tools retain parameters with the same name', () async {
        final decision = await plan(const [
          ModelToolCall(toolName: 'other', arguments: {}, sequence: 0),
          ModelToolCall(
            toolName: 'other',
            arguments: {'final_delivery': true},
            sequence: 1,
          ),
        ]);
        expect(decision.toolCalls, hasLength(2));
        expect(decision.toolCalls.last.arguments['final_delivery'], isTrue);
        expect(TurnDelivery.requested(decision.toolCalls), isFalse);
      });
    });

    test('planNextDecision passes visible tool schemas into native planner',
        () async {
      final llm = _NativeDecisionLLM(
        decision: const ModelTurnDecision(
          toolCalls: [],
          assistantMessage: 'ok',
          providerState: {},
          isTerminal: true,
        ),
      );
      final service = AgentPlannerService(
        llm: llm,
        toolPolicyService: await _createToolPolicyService(),
        availableTools: const [
          ToolDefinition(
            name: 'web_search',
            title: '联网搜索',
            descriptionForModel: '当用户需要最新外部资料时使用。',
            argumentSchema: ToolArgumentSchema(
              properties: {
                'query': ToolArgumentProperty.string(description: '搜索词'),
              },
              required: ['query'],
            ),
          ),
        ],
      );

      await service.planNextDecision(
        turn: ChatTurn(
          id: 1,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '帮我查一下最新资料',
        ),
        transcript: [_userEvent()],
        steps: const [],
        config: ChatConfig(systemPrompt: ''),
        limits: const AgentLoopLimits(),
        carriers: const [
          SyntheticCarrier.user('帮我看下本地的文件夹都有哪些文件'),
          RawAssistantCarrier(
            apiStyle: ChatTurnProviderStyle.anthropicMessages,
            rawJson: {
              'role': 'assistant',
              'content': [
                {
                  'type': 'thinking',
                  'thinking': '我要先列出目录。',
                  'signature': 'sig_1',
                },
                {
                  'type': 'tool_use',
                  'id': 'call_function_123',
                  'name': 'LS',
                  'input': {'path': '.'},
                },
              ],
            },
          ),
          SyntheticCarrier.toolResult(
            toolCallId: 'call_function_123',
            content: 'LS path: .\nentries: empty',
          ),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
      );

      expect(llm.lastToolOptions, isNotNull);
      expect(llm.lastToolOptions!.single.name, 'web_search');
      expect(llm.lastToolOptions!.single.inputSchema['required'], ['query']);
    });

    test(
        'planNextDecision builds anthropic continuation with tool_use followed by tool_result',
        () async {
      final llm = _NativeDecisionLLM(
        decision: const ModelTurnDecision(
          toolCalls: [],
          assistantMessage: '继续处理',
          providerState: {'message_id': 'msg_next'},
          isTerminal: true,
        ),
      );
      final service = AgentPlannerService(llm: llm);

      await service.planNextDecision(
        turn: ChatTurn(
          id: 3,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '继续完成方案',
          providerStyle: ChatTurnProviderStyle.anthropicMessages,
          providerStateJson: const {'message_id': 'msg_prev'},
        ),
        transcript: [
          ChatEvent(
            turnId: 3,
            groupId: 1,
            sequence: 1,
            eventType: ChatEventType.userMessage,
            role: MessageRole.user,
            content: '继续完成方案',
          ),
          ChatEvent(
            turnId: 3,
            groupId: 1,
            sequence: 2,
            eventType: ChatEventType.assistantToolCall,
            role: MessageRole.assistant,
            content: '准备执行工具：向用户提问',
            payloadJson: const {
              'toolName': 'ask_user_question',
              'arguments': {
                'questions': [
                  {'id': 'platform', 'question': '目标平台是什么？'},
                ],
              },
              'providerCallId': 'call_function_123',
              'providerResponseId': 'msg_prev',
            },
          ),
          ChatEvent(
            turnId: 3,
            groupId: 1,
            sequence: 3,
            eventType: ChatEventType.userInteractionResult,
            role: MessageRole.system,
            content: 'User answered AskUserQuestion:\n- 目标平台: Android',
            payloadJson: const {
              'answersByQuestionId': {'platform': 'Android'},
              'providerCallId': 'call_function_123',
            },
          ),
        ],
        steps: const [],
        config: ChatConfig(systemPrompt: ''),
        limits: const AgentLoopLimits(),
        carriers: const [
          SyntheticCarrier.user('继续完成方案'),
          SyntheticCarrier.toolResult(
            toolCallId: 'call_function_123',
            content: 'User answered AskUserQuestion:\n- 目标平台: Android',
          ),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
      );

      final projectedTexts =
          llm.lastMessages.map((message) => message.text).join('\n');
      expect(
        projectedTexts,
        contains('User answered AskUserQuestion:\n- 目标平台: Android'),
      );
    });

    test(
        'planNextDecision builds anthropic ask-user continuation from interaction result transcript',
        () async {
      final llm = _NativeDecisionLLM(
        decision: const ModelTurnDecision(
          toolCalls: [],
          assistantMessage: '继续处理',
          providerState: {'message_id': 'msg_next'},
          isTerminal: true,
        ),
      );
      final service = AgentPlannerService(llm: llm);

      await service.planNextDecision(
        turn: ChatTurn(
          id: 33,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '你创建了吗',
          providerStyle: ChatTurnProviderStyle.anthropicMessages,
          providerStateJson: const {
            'message_id': '06418bf486e1aa2f9804b3dbc093eab2',
          },
        ),
        transcript: [
          ChatEvent(
            turnId: 33,
            groupId: 1,
            sequence: 1,
            eventType: ChatEventType.userMessage,
            role: MessageRole.user,
            content: '帮我制作一个精美的HTML介绍中国各地美食从夯到拉的排序',
          ),
          ChatEvent(
            turnId: 33,
            groupId: 1,
            sequence: 2,
            eventType: ChatEventType.assistantQuestionPrompt,
            role: MessageRole.assistant,
            content: '您想要按什么顺序排列美食？',
            payloadJson: const {
              'toolName': 'ask_user_question',
              'questions': [
                {'id': 'sort_method', 'question': '您想要按什么顺序排列美食？'},
              ],
              'providerCallId': 'call_function_ujx5ah3p2ec4_1',
              'providerResponseId': '06418bf486e1aa2f9804b3dbc093eab2',
            },
          ),
          ChatEvent(
            turnId: 33,
            groupId: 1,
            sequence: 3,
            eventType: ChatEventType.userInteractionResult,
            role: MessageRole.system,
            content: 'User answered AskUserQuestion:\n- 排序方式: 按地区（由南到北）',
            payloadJson: const {
              'answersByQuestionId': {'sort_method': '按地区（由南到北）'},
              'providerCallId': 'call_function_ujx5ah3p2ec4_1',
            },
          ),
        ],
        steps: const [],
        config: ChatConfig(systemPrompt: ''),
        limits: const AgentLoopLimits(),
        carriers: const [
          SyntheticCarrier.user('帮我制作一个精美的HTML介绍中国各地美食从夯到拉的排序'),
          SyntheticCarrier.toolResult(
            toolCallId: 'call_function_ujx5ah3p2ec4_1',
            content: 'User answered AskUserQuestion:\n- 排序方式: 按地区（由南到北）',
          ),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
      );

      final projectedTexts =
          llm.lastMessages.map((message) => message.text).join('\n');
      expect(
        projectedTexts,
        contains('User answered AskUserQuestion:\n- 排序方式: 按地区（由南到北）'),
      );
    });

    test(
        'planNextDecision appends anthropic tool_result from transcript when provider content blocks already contain tool_use',
        () async {
      final llm = _NativeDecisionLLM(
        decision: const ModelTurnDecision(
          toolCalls: [],
          assistantMessage: '继续处理',
          providerState: {'message_id': 'msg_next'},
          isTerminal: true,
        ),
      );
      final service = AgentPlannerService(llm: llm);

      await service.planNextDecision(
        turn: ChatTurn(
          id: 4,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '帮我看下本地的文件夹都有哪些文件',
          providerStyle: ChatTurnProviderStyle.anthropicMessages,
          providerStateJson: const {
            'message_id': 'msg_prev',
            'content_blocks': [
              {
                'type': 'thinking',
                'thinking': '我要先列出目录。',
                'signature': 'sig_1',
              },
              {
                'type': 'tool_use',
                'id': 'call_function_123',
                'name': 'LS',
                'input': {'path': '.'},
              },
            ],
          },
        ),
        transcript: [
          ChatEvent(
            turnId: 4,
            groupId: 1,
            sequence: 1,
            eventType: ChatEventType.userMessage,
            role: MessageRole.user,
            content: '帮我看下本地的文件夹都有哪些文件',
          ),
          ChatEvent(
            turnId: 4,
            groupId: 1,
            sequence: 2,
            eventType: ChatEventType.assistantToolCall,
            role: MessageRole.assistant,
            content: '准备执行工具：列出目录',
            payloadJson: const {
              'toolName': 'LS',
              'arguments': {'path': '.'},
              'providerCallId': 'call_function_123',
            },
          ),
          ChatEvent(
            turnId: 4,
            groupId: 1,
            sequence: 3,
            eventType: ChatEventType.toolResult,
            role: MessageRole.system,
            content: '已列出目录：.',
            payloadJson: const {
              'toolName': 'LS',
              'summary': '已列出目录：.',
              'status': 'success',
              'data': {
                'path': '.',
                'entries': [],
              },
              'providerCallId': 'call_function_123',
            },
          ),
        ],
        steps: const [],
        config: ChatConfig(systemPrompt: ''),
        limits: const AgentLoopLimits(),
        carriers: const [
          SyntheticCarrier.user('帮我看下本地的文件夹都有哪些文件'),
          RawAssistantCarrier(
            apiStyle: ChatTurnProviderStyle.anthropicMessages,
            rawJson: {
              'role': 'assistant',
              'content': [
                {
                  'type': 'thinking',
                  'thinking': '我要先列出目录。',
                  'signature': 'sig_1',
                },
                {
                  'type': 'tool_use',
                  'id': 'call_function_123',
                  'name': 'LS',
                  'input': {'path': '.'},
                },
              ],
            },
          ),
          SyntheticCarrier.toolResult(
            toolCallId: 'call_function_123',
            content: 'LS path: .\nentries: empty',
          ),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
      );

      final projectedTexts =
          llm.lastMessages.map((message) => message.text).join('\n');
      expect(projectedTexts, contains('LS path: .'));
      expect(projectedTexts, contains('entries: empty'));
    });

    test(
        'planNextDecision groups anthropic multi-tool results into one immediate user continuation message',
        () async {
      final llm = _NativeDecisionLLM(
        decision: const ModelTurnDecision(
          toolCalls: [],
          assistantMessage: '继续处理',
          providerState: {'message_id': 'msg_next'},
          isTerminal: true,
        ),
      );
      final service = AgentPlannerService(llm: llm);

      await service.planNextDecision(
        turn: ChatTurn(
          id: 5,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '继续整理 Google 最新新闻',
          providerStyle: ChatTurnProviderStyle.anthropicMessages,
          providerStateJson: const {
            'message_id': 'msg_prev_multi',
            'content_blocks': [
              {
                'type': 'thinking',
                'thinking': '我要补充细节。',
                'signature': 'sig_multi',
              },
              {
                'type': 'tool_use',
                'id': 'call_00',
                'name': 'fetch_webpage',
                'input': {'url': 'https://example.com/a'},
              },
              {
                'type': 'tool_use',
                'id': 'call_01',
                'name': 'fetch_webpage',
                'input': {'url': 'https://example.com/b'},
              },
              {
                'type': 'tool_use',
                'id': 'call_02',
                'name': 'web_search',
                'input': {'query': 'Google latest news 2026'},
              },
            ],
          },
        ),
        transcript: [
          ChatEvent(
            turnId: 5,
            groupId: 1,
            sequence: 1,
            eventType: ChatEventType.userMessage,
            role: MessageRole.user,
            content: '继续整理 Google 最新新闻',
          ),
          ChatEvent(
            turnId: 5,
            groupId: 1,
            sequence: 2,
            eventType: ChatEventType.toolResult,
            role: MessageRole.system,
            content: '抓取页面 A 完成',
            payloadJson: const {
              'toolName': 'fetch_webpage',
              'summary': '抓取页面 A 完成',
              'status': 'success',
              'providerCallId': 'call_00',
              'data': {
                'url': 'https://example.com/a',
                'processedContent': '页面 A 的正文摘要',
              },
            },
          ),
          ChatEvent(
            turnId: 5,
            groupId: 1,
            sequence: 3,
            eventType: ChatEventType.toolError,
            role: MessageRole.system,
            content: '抓取页面 B 失败',
            payloadJson: const {
              'toolName': 'fetch_webpage',
              'summary': '抓取页面 B 失败',
              'status': 'failure',
              'errorMessage': 'network_timeout',
              'providerCallId': 'call_01',
            },
          ),
          ChatEvent(
            turnId: 5,
            groupId: 1,
            sequence: 4,
            eventType: ChatEventType.toolResult,
            role: MessageRole.system,
            content: '联网搜索完成',
            payloadJson: const {
              'toolName': 'web_search',
              'summary': '联网搜索完成',
              'status': 'success',
              'providerCallId': 'call_02',
              'data': {
                'query': 'Google latest news 2026',
                'results': [
                  {
                    'title': 'Google latest news 2026',
                    'url': 'https://example.com/google-news',
                    'snippet': 'Top result snippet',
                  },
                ],
              },
            },
          ),
        ],
        steps: const [],
        config: ChatConfig(systemPrompt: ''),
        limits: const AgentLoopLimits(),
        carriers: const [
          SyntheticCarrier.user('继续整理 Google 最新新闻'),
          RawAssistantCarrier(
            apiStyle: ChatTurnProviderStyle.anthropicMessages,
            rawJson: {
              'role': 'assistant',
              'content': [
                {
                  'type': 'thinking',
                  'thinking': '我要补充细节。',
                  'signature': 'sig_multi',
                },
                {
                  'type': 'tool_use',
                  'id': 'call_00',
                  'name': 'fetch_webpage',
                  'input': {'url': 'https://example.com/a'},
                },
                {
                  'type': 'tool_use',
                  'id': 'call_01',
                  'name': 'fetch_webpage',
                  'input': {'url': 'https://example.com/b'},
                },
                {
                  'type': 'tool_use',
                  'id': 'call_02',
                  'name': 'web_search',
                  'input': {'query': 'Google latest news 2026'},
                },
              ],
            },
          ),
          SyntheticCarrier.toolResult(
            toolCallId: 'call_00',
            content: 'fetch_webpage url: https://example.com/a\n页面 A 的正文摘要',
          ),
          SyntheticCarrier.toolResult(
            toolCallId: 'call_01',
            content: 'fetch_webpage failed: network_timeout',
          ),
          SyntheticCarrier.toolResult(
            toolCallId: 'call_02',
            content:
                'web_search query: Google latest news 2026\n1. Google latest news 2026 - https://example.com/google-news\nsnippet: Top result snippet',
          ),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
      );

      // A system prompt may legitimately name the same tools. Check the
      // actual continuation and the call association, not keyword frequency.
      final calls = llm.lastCarriers.whereType<RawAssistantCarrier>().single;
      final results = llm.lastCarriers
          .skip(llm.lastCarriers.indexOf(calls) + 1)
          .cast<SyntheticCarrier>()
          .toList();
      expect(results.map((c) => c.role), everyElement(SyntheticRole.toolResult));
      expect(results.map((c) => c.toolCallId), ['call_00', 'call_01', 'call_02']);
      final toolResultTexts = results.map((c) => c.content);
      expect(toolResultTexts.join('\n'),
          contains('fetch_webpage url: https://example.com/a'));
      expect(toolResultTexts.join('\n'), contains('页面 A 的正文摘要'));
      expect(toolResultTexts.join('\n'),
          contains('fetch_webpage failed: network_timeout'));
      expect(toolResultTexts.join('\n'),
          contains('web_search query: Google latest news 2026'));
    });

    test(
        'planNextDecision includes every transcript tool result when one turn contains five tool outcomes',
        () async {
      final llm = _NativeDecisionLLM(
        decision: const ModelTurnDecision(
          toolCalls: [],
          assistantMessage: '继续处理',
          providerState: {'message_id': 'msg_next'},
          isTerminal: true,
        ),
      );
      final service = AgentPlannerService(llm: llm);

      await service.planNextDecision(
        turn: ChatTurn(
          id: 6,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '继续整理 Google 最新新闻',
          providerStyle: ChatTurnProviderStyle.anthropicMessages,
          providerStateJson: const {
            'message_id': 'msg_prev_five',
            'content_blocks': [
              {
                'type': 'thinking',
                'thinking': '我要补充细节。',
                'signature': 'sig_five',
              },
              {
                'type': 'tool_use',
                'id': 'call_00',
                'name': 'fetch_webpage',
                'input': {'url': 'https://example.com/a'},
              },
              {
                'type': 'tool_use',
                'id': 'call_01',
                'name': 'fetch_webpage',
                'input': {'url': 'https://example.com/b'},
              },
              {
                'type': 'tool_use',
                'id': 'call_02',
                'name': 'fetch_webpage',
                'input': {'url': 'https://example.com/c'},
              },
              {
                'type': 'tool_use',
                'id': 'call_03',
                'name': 'fetch_webpage',
                'input': {'url': 'https://example.com/d'},
              },
              {
                'type': 'tool_use',
                'id': 'call_04',
                'name': 'fetch_webpage',
                'input': {'url': 'https://example.com/e'},
              },
            ],
          },
        ),
        transcript: [
          ChatEvent(
            turnId: 6,
            groupId: 1,
            sequence: 1,
            eventType: ChatEventType.userMessage,
            role: MessageRole.user,
            content: '继续整理 Google 最新新闻',
          ),
          ChatEvent(
            turnId: 6,
            groupId: 1,
            sequence: 2,
            eventType: ChatEventType.toolError,
            role: MessageRole.system,
            content: '页面 A 失败',
            payloadJson: const {
              'toolName': 'fetch_webpage',
              'summary': '页面 A 失败',
              'status': 'failure',
              'errorMessage': 'network_error',
              'providerCallId': 'call_00',
            },
          ),
          ChatEvent(
            turnId: 6,
            groupId: 1,
            sequence: 3,
            eventType: ChatEventType.toolResult,
            role: MessageRole.system,
            content: '页面 B 完成',
            payloadJson: const {
              'toolName': 'fetch_webpage',
              'summary': '页面 B 完成',
              'status': 'success',
              'providerCallId': 'call_01',
              'data': {
                'url': 'https://example.com/b',
                'processedContent': '页面 B 的结构化结果',
              },
            },
          ),
          ChatEvent(
            turnId: 6,
            groupId: 1,
            sequence: 4,
            eventType: ChatEventType.toolError,
            role: MessageRole.system,
            content: '页面 C 失败',
            payloadJson: const {
              'toolName': 'fetch_webpage',
              'summary': '页面 C 失败',
              'status': 'failure',
              'errorMessage': 'timeout',
              'providerCallId': 'call_02',
            },
          ),
          ChatEvent(
            turnId: 6,
            groupId: 1,
            sequence: 5,
            eventType: ChatEventType.toolError,
            role: MessageRole.system,
            content: '页面 D 失败',
            payloadJson: const {
              'toolName': 'fetch_webpage',
              'summary': '页面 D 失败',
              'status': 'failure',
              'errorMessage': 'network_error',
              'providerCallId': 'call_03',
            },
          ),
          ChatEvent(
            turnId: 6,
            groupId: 1,
            sequence: 6,
            eventType: ChatEventType.toolError,
            role: MessageRole.system,
            content: '页面 E 失败',
            payloadJson: const {
              'toolName': 'fetch_webpage',
              'summary': '页面 E 失败',
              'status': 'failure',
              'errorMessage': 'network_error',
              'providerCallId': 'call_04',
            },
          ),
        ],
        steps: const [],
        config: ChatConfig(systemPrompt: ''),
        limits: const AgentLoopLimits(),
        carriers: const [
          SyntheticCarrier.user('继续整理 Google 最新新闻'),
          RawAssistantCarrier(
            apiStyle: ChatTurnProviderStyle.anthropicMessages,
            rawJson: {
              'role': 'assistant',
              'content': [
                {
                  'type': 'thinking',
                  'thinking': '我要补充细节。',
                  'signature': 'sig_five',
                },
                {
                  'type': 'tool_use',
                  'id': 'call_00',
                  'name': 'fetch_webpage',
                  'input': {'url': 'https://example.com/a'},
                },
                {
                  'type': 'tool_use',
                  'id': 'call_01',
                  'name': 'fetch_webpage',
                  'input': {'url': 'https://example.com/b'},
                },
                {
                  'type': 'tool_use',
                  'id': 'call_02',
                  'name': 'fetch_webpage',
                  'input': {'url': 'https://example.com/c'},
                },
                {
                  'type': 'tool_use',
                  'id': 'call_03',
                  'name': 'fetch_webpage',
                  'input': {'url': 'https://example.com/d'},
                },
                {
                  'type': 'tool_use',
                  'id': 'call_04',
                  'name': 'fetch_webpage',
                  'input': {'url': 'https://example.com/e'},
                },
              ],
            },
          ),
          SyntheticCarrier.toolResult(
            toolCallId: 'call_00',
            content: 'fetch_webpage failed: network_error',
          ),
          SyntheticCarrier.toolResult(
            toolCallId: 'call_01',
            content: 'fetch_webpage url: https://example.com/b\n页面 B 的结构化结果',
          ),
          SyntheticCarrier.toolResult(
            toolCallId: 'call_02',
            content: 'fetch_webpage failed: timeout',
          ),
          SyntheticCarrier.toolResult(
            toolCallId: 'call_03',
            content: 'fetch_webpage failed: network_error',
          ),
          SyntheticCarrier.toolResult(
            toolCallId: 'call_04',
            content: 'fetch_webpage failed: network_error',
          ),
        ],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
      );

      final projectedText =
          llm.lastMessages.map((message) => message.text).join('\n');
      expect(projectedText, contains('fetch_webpage failed: network_error'));
      expect(projectedText, contains('fetch_webpage failed: timeout'));
      expect(
          projectedText, contains('fetch_webpage url: https://example.com/b'));
      expect(projectedText, contains('页面 B 的结构化结果'));
    });

    test('planNextDecision parses native planner tool choice directly',
        () async {
      final llm = _NativeDecisionLLM(
        decision: const ModelTurnDecision(
          toolCalls: [
            ModelToolCall(
              toolName: 'fetch_webpage',
              arguments: {'url': 'https://example.com'},
              sequence: 1,
            ),
          ],
          assistantMessage: null,
          providerState: {},
          isTerminal: false,
        ),
      );
      final service = AgentPlannerService(
        llm: llm,
        toolPolicyService: await _createToolPolicyService(),
        availableTools: const [
          ToolDefinition(
            name: 'fetch_webpage',
            title: '读取网页',
            descriptionForModel: '当用户已经提供 URL 时使用。',
            argumentSchema: ToolArgumentSchema(
              properties: {
                'url': ToolArgumentProperty.string(description: '网页链接'),
              },
              required: ['url'],
            ),
          ),
        ],
      );

      final result = await service.planNextDecision(
        turn: ChatTurn(
          id: 1,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '帮我读这个 https://example.com',
        ),
        transcript: [_userEvent()],
        steps: const [],
        config: ChatConfig(systemPrompt: ''),
        limits: const AgentLoopLimits(),
        carriers: const [],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
      );

      expect(result, isNotNull);
      expect(result!.toolCalls, hasLength(1));
      expect(result.toolCalls.single.toolName, 'fetch_webpage');
      expect(result.toolCalls.single.arguments,
          containsPair('url', 'https://example.com'));
    });
    test(
        'forwards runtime planner stream entries without changing decision flow',
        () async {
      final emittedEvents = <StreamingMessageEvent>[];
      final traceEvents = <PlannerRequestTraceEvent>[];
      final llm = _RuntimeStreamingDecisionLLM(
        decision: const ModelTurnDecision(
          toolCalls: [],
          assistantMessage: 'ok',
          providerState: {},
          isTerminal: true,
        ),
        runtimeEvents: const [
          StreamingContentBlockStartEvent(
            messageId: 'runtime_turn',
            contentBlockId: 'runtime_turn:tool:call_1',
            blockType: StreamingContentBlockType.toolUse,
            toolUseId: 'call_1',
            toolName: 'create_visualization',
          ),
        ],
      );
      final service = AgentPlannerService(
        llm: llm,
        onPlannerRuntimeStream: (event) {
          emittedEvents.add(event);
        },
        onPlannerRequestTrace: (event) {
          traceEvents.add(event);
        },
      );

      final decision = await service.planNextDecision(
        turn: _turn(),
        transcript: [_userEvent()],
        steps: const [],
        config: ChatConfig(systemPrompt: ''),
        limits: const AgentLoopLimits(),
        carriers: const [],
        activeApiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        currentTurnRunning: false,
      );

      expect(decision?.assistantMessage, 'ok');
      expect(emittedEvents, hasLength(1));
      expect(
        traceEvents.map((event) => event.stage).toList(),
        [
          PlannerRequestTraceStage.requestStarted,
          PlannerRequestTraceStage.firstChunk,
          PlannerRequestTraceStage.requestCompleted,
        ],
      );
      expect(traceEvents.last.phase, 'final_answer');
      expect(
        emittedEvents.single,
        isA<StreamingContentBlockStartEvent>()
            .having((event) => event.messageId, 'messageId', 'runtime_turn'),
      );
    });
  });
}

ChatTurn _turn({
  String userInput = '帮我回忆刚才聊到的数据库版本',
}) =>
    ChatTurn(
      id: 1,
      groupId: 1,
      status: ChatTurnStatus.running,
      userInput: userInput,
    );

ChatEvent _userEvent() => ChatEvent(
      turnId: 1,
      groupId: 1,
      sequence: 1,
      eventType: ChatEventType.userMessage,
      role: MessageRole.user,
      content: '帮我回忆刚才聊到的数据库版本',
    );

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

class _HistoryPolicy extends Fake implements ToolPolicyService {
  _HistoryPolicy(this.blocked);
  final bool blocked;

  @override
  Future<ToolAccessSnapshot> resolveToolAccess(
    ToolDefinition tool, {
    List<ChatEvent> currentTurnEvents = const [],
  }) async =>
      ToolAccessSnapshot.fromLegacyDefinition(
          definition: tool, isBlocked: blocked);
}

class _AllowPlannerTools extends Fake implements ToolPolicyService {
  @override
  Future<ToolAccessSnapshot> resolveToolAccess(
    ToolDefinition tool, {
    List<ChatEvent> currentTurnEvents = const [],
  }) async =>
      ToolAccessSnapshot.autoRun(definition: tool);
}

class _StageProbe extends PromptCatalog {
  const _StageProbe();

  @override
  String communication(PromptLocale locale) => '[communication/${locale.name}]';

  @override
  String stageDelta(PromptStage stage, PromptLocale locale) =>
      '[${stage.name}/${locale.name}]';
}

class _NativeDecisionLLM implements BaseLLM {
  final ModelTurnDecision decision;
  List<ChatMessage> lastMessages = const [];
  List<PlannerContextCarrier> lastCarriers = const [];
  ChatConfig? lastConfig;
  List<PlannerToolOption>? lastToolOptions;

  _NativeDecisionLLM({required this.decision});

  @override
  Map<String, dynamic> get config => const {};

  @override
  String getModelName(ChatConfig config) => 'native-decision';

  @override
  Future<ModelTurnDecision?> planTurnDecision({
    required List<PlannerContextCarrier> carriers,
    required ChatTurnProviderStyle activeApiStyle,
    required bool currentTurnRunning,
    required ChatConfig config,
    required List<PlannerToolOption> availableTools,
    void Function(LlmRetryProgress progress)? onRetryScheduled,
  }) async {
    lastCarriers = List.unmodifiable(carriers);
    // Convert carriers to ChatMessages for legacy test assertions.
    lastMessages = [
      for (final c in carriers)
        if (c is SyntheticCarrier)
          ChatMessage(
            text: c.content,
            role: switch (c.role) {
              SyntheticRole.system => MessageRole.system,
              SyntheticRole.user => MessageRole.user,
              SyntheticRole.toolResult => MessageRole.user,
            },
          )
        else if (c is RawAssistantCarrier)
          ChatMessage(
            text: _rawAssistantPreview(c.rawJson),
            role: MessageRole.assistant,
          ),
    ];
    lastConfig = config;
    lastToolOptions = List<PlannerToolOption>.from(availableTools);
    return decision;
  }

  @override
  Future<String> processWebpageContent({
    required String webpageContent,
    required String prompt,
  }) async =>
      '';

  @override
  Future<String> summarizeConversation(List<ChatMessage> messages) async =>
      'summary';

  String _rawAssistantPreview(Map<String, dynamic> rawJson) {
    final content = rawJson['content'];
    if (content is String) {
      return content;
    }
    if (content is List) {
      final parts = <String>[];
      for (final item in content) {
        if (item is! Map) {
          continue;
        }
        final block = Map<String, dynamic>.from(item);
        final type = block['type']?.toString();
        switch (type) {
          case 'text':
            final text = block['text']?.toString();
            if (text != null && text.isNotEmpty) {
              parts.add(text);
            }
          case 'thinking':
            final thinking = block['thinking']?.toString();
            if (thinking != null && thinking.isNotEmpty) {
              parts.add(thinking);
            }
          case 'tool_use':
            final name = block['name']?.toString();
            if (name != null && name.isNotEmpty) {
              parts.add('[tool_use] $name');
            }
        }
      }
      return parts.join('\n');
    }
    return '';
  }
}

class _NativeNullPlannerLLM implements BaseLLM {
  int nativeAttempts = 0;

  @override
  Map<String, dynamic> get config => const {};

  @override
  String getModelName(ChatConfig config) => 'native-null';

  @override
  Future<ModelTurnDecision?> planTurnDecision({
    required List<PlannerContextCarrier> carriers,
    required ChatTurnProviderStyle activeApiStyle,
    required bool currentTurnRunning,
    required ChatConfig config,
    required List<PlannerToolOption> availableTools,
    void Function(LlmRetryProgress progress)? onRetryScheduled,
  }) async {
    nativeAttempts += 1;
    return null;
  }

  @override
  Future<String> processWebpageContent({
    required String webpageContent,
    required String prompt,
  }) async =>
      '';

  @override
  Future<String> summarizeConversation(List<ChatMessage> messages) async =>
      'summary';
}

class _ThrowingNativePlannerLLM implements BaseLLM {
  _ThrowingNativePlannerLLM([Object? error])
      : _error = error ?? Exception('native planner unavailable');

  final Object _error;
  int nativeAttempts = 0;

  @override
  Map<String, dynamic> get config => const {};

  @override
  String getModelName(ChatConfig config) => 'throwing-native';

  @override
  Future<ModelTurnDecision?> planTurnDecision({
    required List<PlannerContextCarrier> carriers,
    required ChatTurnProviderStyle activeApiStyle,
    required bool currentTurnRunning,
    required ChatConfig config,
    required List<PlannerToolOption> availableTools,
    void Function(LlmRetryProgress progress)? onRetryScheduled,
  }) async {
    nativeAttempts += 1;
    throw _error;
  }

  @override
  Future<String> processWebpageContent({
    required String webpageContent,
    required String prompt,
  }) async =>
      '';

  @override
  Future<String> summarizeConversation(List<ChatMessage> messages) async =>
      'summary';
}

class _BlockedPlannerLLM extends Fake implements BaseLLM {
  final started = Completer<void>();
  final release = Completer<void>();

  @override
  Future<ModelTurnDecision?> planTurnDecision({
    required List<PlannerContextCarrier> carriers,
    required ChatTurnProviderStyle activeApiStyle,
    required bool currentTurnRunning,
    required ChatConfig config,
    required List<PlannerToolOption> availableTools,
    void Function(LlmRetryProgress progress)? onRetryScheduled,
  }) async {
    started.complete();
    await release.future;
    onRetryScheduled?.call(const LlmRetryProgress(
      label: 'late',
      attempt: 1,
      maxAttempts: 2,
      delay: Duration.zero,
      error: 'late',
    ));
    config.onPlannerRuntimeStream?.call(
      const StreamingMessageStopEvent(messageId: 'stale'),
    );
    return const ModelTurnDecision(
      assistantMessage: null,
      toolCalls: [
        ModelToolCall(
          toolName: 'fetch_webpage',
          arguments: {'url': 'https://example.com'},
          sequence: 0,
        ),
      ],
      providerState: {},
      isTerminal: false,
    );
  }
}

class _RuntimeStreamingDecisionLLM implements BaseLLM {
  _RuntimeStreamingDecisionLLM({
    required this.decision,
    required this.runtimeEvents,
  });

  final ModelTurnDecision decision;
  final List<StreamingMessageEvent> runtimeEvents;

  @override
  Map<String, dynamic> get config => const {};

  @override
  String getModelName(ChatConfig config) => 'runtime-streaming-native';

  @override
  Future<ModelTurnDecision?> planTurnDecision({
    required List<PlannerContextCarrier> carriers,
    required ChatTurnProviderStyle activeApiStyle,
    required bool currentTurnRunning,
    required ChatConfig config,
    required List<PlannerToolOption> availableTools,
    void Function(LlmRetryProgress progress)? onRetryScheduled,
  }) async {
    for (final event in runtimeEvents) {
      config.onPlannerRuntimeStream?.call(event);
    }
    return decision;
  }

  @override
  Future<String> processWebpageContent({
    required String webpageContent,
    required String prompt,
  }) async =>
      '';

  @override
  Future<String> summarizeConversation(List<ChatMessage> messages) async =>
      'summary';
}
