
import 'package:ai_chat/models/agent/agent_action.dart';
import 'package:ai_chat/models/agent/agent_loop_limits.dart';
import 'package:ai_chat/models/agent/model_tool_call.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/tool/tool_argument_property.dart';
import 'package:ai_chat/models/tool/tool_argument_schema.dart';
import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/tool/tool_call.dart';
import 'package:ai_chat/models/tool/tool_definition.dart';
import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/repositories/session_context_snapshot_repository.dart';
import 'package:ai_chat/services/agent_planner_service.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/session_context_projector.dart';
import 'package:ai_chat/services/session_context_service.dart';
import 'package:ai_chat/services/session_summary_service.dart';
import 'package:ai_chat/services/turn_harness.dart';
import 'package:ai_chat/services/tool_call_service.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/services/transcript_builder_service.dart';
import 'package:flutter_test/flutter_test.dart';


import 'turn_harness_test_support.dart';

void main() {
  group('TurnHarness', () {
    test(
        'fallback planner carriers drop assistant-projected context instead of '
        'downgrading it to user carriers', () async {
      final eventRepository = InMemoryChatEventRepository();
      final turnRepository = InMemoryChatTurnRepository();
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
        plannerService: NativeDecisionPlannerService(const []),
        turnRepository: turnRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: AlwaysStopVerifier(),
        toolCallService: FakeToolCallService(
          executeResult: const ToolPreparationResult.noTool(),
        ),
        limits: const AgentLoopLimits(maxIterations: 1),
        chatStorage: NoopChatStorage(),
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
        'fails with planner_no_terminal_decision on a later loop after tool execution',
        () async {
      final eventRepository = InMemoryChatEventRepository();
      final turnRepository = InMemoryChatTurnRepository();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 44,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '先查资料，再继续',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;
      final plannerService = RecordingDecisionPlannerService([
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
        turnVerifier: AlwaysStopVerifier(),
        toolCallService: SequencedToolCallService([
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
        chatStorage: NoopChatStorage(),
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
      final eventRepository = InMemoryChatEventRepository();
      final turnRepository = InMemoryChatTurnRepository();
      final sessionContextService = StubSessionContextService();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 45,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '先查版本，再给我结论',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;
      final plannerService = RecordingDecisionPlannerService([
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
        turnVerifier: AlwaysStopVerifier(),
        toolCallService: SequencedToolCallService([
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
        chatStorage: NoopChatStorage(),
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
      final eventRepository = InMemoryChatEventRepository();
      final turnRepository = InMemoryChatTurnRepository();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 46,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '查完后直接告诉我结果',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;
      final plannerService = RecordingDecisionPlannerService(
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
        turnVerifier: AlwaysStopVerifier(),
        toolCallService: SequencedToolCallService([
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
        chatStorage: NoopChatStorage(),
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
      final eventRepository = InMemoryChatEventRepository();
      final turnRepository = InMemoryChatTurnRepository();
      final stepRepository = InMemoryChatTurnStepRepository();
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
      final llm = AssertingLoopPlannerLLM();
      final harness = TurnHarness(
        plannerService: AgentPlannerService(
          llm: llm,
          toolPolicyService: await createToolPolicyService(),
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
        turnVerifier: AlwaysStopVerifier(),
        toolCallService: SequencedToolCallService([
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
            NoopChatStorage(),
          ),
          chatStorage: NoopChatStorage(),
          contextProjector: SessionContextProjector(),
          tokenBudgetService: testTokenBudgetService(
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
        chatStorage: NoopChatStorage(),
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
        'records planner request failure as turn status and surfaces failure message as final answer',
        () async {
      final eventRepository = InMemoryChatEventRepository();
      final turnRepository = InMemoryChatTurnRepository();
      final turn = ChatTurn(
        id: 7,
        groupId: 1,
        status: ChatTurnStatus.running,
        userInput: '帮我联网查最新进展',
      );
      await turnRepository.createTurn(turn);

      final harness = TurnHarness(
        plannerService: FakePlannerService([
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
        turnVerifier: AlwaysStopVerifier(),
        toolCallService: FakeToolCallService(
          executeResult: const ToolPreparationResult.noTool(),
        ),
        limits: const AgentLoopLimits(maxIterations: 4),
        chatStorage: NoopChatStorage(),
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
      final eventRepository = InMemoryChatEventRepository();
      final turnRepository = InMemoryChatTurnRepository();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 8,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '帮我联网搜索 Claude 最新进展',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;
      final plannerService = FakePlannerService([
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
        turnVerifier: AlwaysStopVerifier(),
        toolCallService: FakeToolCallService(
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
        chatStorage: NoopChatStorage(),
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
      final eventRepository = InMemoryChatEventRepository();
      final turnRepository = InMemoryChatTurnRepository();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 81,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '继续编辑爱好笔记',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;
      final plannerService = FakePlannerService([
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
        turnVerifier: AlwaysStopVerifier(),
        toolCallService: FakeToolCallService(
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
        chatStorage: NoopChatStorage(),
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
      final eventRepository = InMemoryChatEventRepository();
      final turnRepository = InMemoryChatTurnRepository();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 8,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '帮我查数据库版本',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;
      final plannerService = NativeDecisionPlannerService([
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
        turnVerifier: AlwaysStopVerifier(),
        toolCallService: FakeToolCallService(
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
        chatStorage: NoopChatStorage(),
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
      final eventRepository = InMemoryChatEventRepository();
      final turnRepository = InMemoryChatTurnRepository();
      final stepRepository = InMemoryChatTurnStepRepository();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 9,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '先从聊天记录里找出数据库版本和发版时间，保存成笔记，再提醒我今晚 8 点同步给测试同学',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;
      final plannerService = NativeDecisionPlannerService([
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
        turnVerifier: AlwaysStopVerifier(),
        toolCallService: SequencedToolCallService([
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
        chatStorage: NoopChatStorage(),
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
