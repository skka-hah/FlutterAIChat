
import 'package:ai_chat/models/agent/agent_action.dart';
import 'package:ai_chat/models/agent/agent_loop_limits.dart';
import 'package:ai_chat/models/agent/model_tool_call.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/tool/tool_access_snapshot.dart';
import 'package:ai_chat/models/tool/tool_argument_property.dart';
import 'package:ai_chat/models/tool/tool_argument_schema.dart';
import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/tool/tool_call.dart';
import 'package:ai_chat/models/tool/tool_definition.dart';
import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/models/tool/tool_policy.dart';
import 'package:ai_chat/services/agent_planner_service.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/decision_tool_call_executor.dart';
import 'package:ai_chat/services/turn_harness.dart';
import 'package:ai_chat/services/turn_verifier.dart';
import 'package:ai_chat/services/tool_call_service.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/services/transcript_builder_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ai_chat/tools/handlers/fetch_webpage_tool_handler.dart';
import 'package:ai_chat/tools/handlers/glob_tool_handler.dart';
import 'package:ai_chat/tools/handlers/grep_tool_handler.dart';
import 'package:ai_chat/tools/handlers/ls_tool_handler.dart';
import 'package:ai_chat/tools/handlers/read_tool_handler.dart';
import 'package:ai_chat/tools/handlers/search_chat_history_tool_handler.dart';
import 'package:ai_chat/tools/handlers/web_search_tool_handler.dart';
import 'package:ai_chat/tools/handlers/write_tool_handler.dart';


import 'turn_harness_test_support.dart';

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
        WebSearchOptions? options,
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
      final eventRepository = InMemoryChatEventRepository();
      final turnRepository = InMemoryChatTurnRepository();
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
        plannerService: NativeDecisionPlannerService([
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
      final finalAnswer = emitted.firstWhere(
        (event) => event.eventType == ChatEventType.finalAnswer,
      );
      expect(finalAnswer.content, '我是你的 AI 助手。');
    });


    test('emits scoped reasoning for tool-use and final-answer decisions',
        () async {
      final eventRepository = InMemoryChatEventRepository();
      final turnRepository = InMemoryChatTurnRepository();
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
        plannerService: NativeDecisionPlannerService([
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
        turnVerifier: AlwaysStopVerifier(),
        toolCallService: FakeToolCallService(
          executeResult: const ToolPreparationResult.noTool(),
        ),
        decisionToolCallExecutor: FakeDecisionToolCallExecutor(),
        limits: const AgentLoopLimits(maxIterations: 4),
        chatStorage: NoopChatStorage(),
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
      final eventRepository = InMemoryChatEventRepository();
      final turnRepository = InMemoryChatTurnRepository();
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
        plannerService: FakePlannerService([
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
        turnVerifier: AlwaysStopVerifier(),
        toolCallService: FakeToolCallService(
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
      final eventRepository = InMemoryChatEventRepository();
      final turnRepository = InMemoryChatTurnRepository();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 11,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '帮我读取文件',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;
      final fakeExecutor = FakeDecisionToolCallExecutor(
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
        plannerService: NativeDecisionPlannerService([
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
        turnVerifier: AlwaysStopVerifier(),
        toolCallService: FakeToolCallService(
          executeResult: const ToolPreparationResult.noTool(),
        ),
        decisionToolCallExecutor: fakeExecutor,
        chatStorage: NoopChatStorage(),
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
        turnRepository: InMemoryChatTurnRepository(),
        eventRepository: InMemoryChatEventRepository(),
        toolCallService: FakeToolCallService(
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


    test('fails turn when tool execution keeps failing beyond limit', () async {
      final eventRepository = InMemoryChatEventRepository();
      final turnRepository = InMemoryChatTurnRepository();
      final turn = ChatTurn(
        id: 3,
        groupId: 1,
        status: ChatTurnStatus.running,
        userInput: '连续调用失败',
      );
      await turnRepository.createTurn(turn);

      final harness = TurnHarness(
        plannerService: FakePlannerService([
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
        turnVerifier: AlwaysStopVerifier(),
        toolCallService: FakeToolCallService(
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
        chatStorage: NoopChatStorage(),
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


    for (final optedIn in [true, false]) {
      test('only verified opted-in output can finish without a text round ($optedIn)', () async {
        final events = InMemoryChatEventRepository();
        final turns = InMemoryChatTurnRepository();
        final id = await turns.createTurn(ChatTurn(
          id: 301,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '做一张互动图',
          providerStyle: ChatTurnProviderStyle.openaiResponses,
          modelName: 'test',
        ));
        final planner = NativeDecisionPlannerService([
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
          turnStepRepository: InMemoryChatTurnStepRepository(),
          eventRepository: events,
          transcriptBuilderService: TranscriptBuilderService(eventRepository: events),
          turnVerifier: AlwaysStopVerifier(),
          toolCallService: FakeToolCallService(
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
          chatStorage: NoopChatStorage(),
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
      final events = InMemoryChatEventRepository();
      final turns = InMemoryChatTurnRepository();
      final id = await turns.createTurn(ChatTurn(
        id: 301,
        groupId: 1,
        status: ChatTurnStatus.running,
        userInput: '先解释分摊方法，再给我一个可保存的小工具。',
        providerStyle: ChatTurnProviderStyle.openaiResponses,
        modelName: 'test',
      ));
      final planner = NativeDecisionPlannerService([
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
        turnStepRepository: InMemoryChatTurnStepRepository(),
        eventRepository: events,
        transcriptBuilderService:
            TranscriptBuilderService(eventRepository: events),
        turnVerifier: TurnVerifier(),
        toolCallService: FakeToolCallService(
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
        chatStorage: NoopChatStorage(),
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
      final eventRepository = InMemoryChatEventRepository();
      final turnRepository = InMemoryChatTurnRepository();
      final stepRepository = InMemoryChatTurnStepRepository();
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
      final plannerService = NativeDecisionPlannerService([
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
        turnVerifier: AlwaysStopVerifier(),
        toolCallService: FakeToolCallService(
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
        chatStorage: NoopChatStorage(),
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
        'continues repeated retrieval steps based on loop state rather than planner patching',
        () async {
      final eventRepository = InMemoryChatEventRepository();
      final turnRepository = InMemoryChatTurnRepository();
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
        plannerService: FakePlannerService([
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
        chatStorage: NoopChatStorage(),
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
      final eventRepository = InMemoryChatEventRepository();
      final turnRepository = InMemoryChatTurnRepository();
      final stepRepository = InMemoryChatTurnStepRepository();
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
          llm: QueuedNativeDecisionLLM([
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
          toolPolicyService: await createToolPolicyService(),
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
        turnVerifier: AlwaysStopVerifier(),
        toolCallService: FakeToolCallService(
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
        chatStorage: NoopChatStorage(),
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

  });
}
