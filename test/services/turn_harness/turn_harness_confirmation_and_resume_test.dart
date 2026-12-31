import 'dart:io';

import 'package:ai_chat/models/agent/agent_action.dart';
import 'package:ai_chat/models/agent/agent_loop_limits.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/tool/tool_access_snapshot.dart';
import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/tool/tool_call.dart';
import 'package:ai_chat/models/tool/tool_definition.dart';
import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/models/tool/tool_policy.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/session_context_snapshot_repository.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/assistant_profile_store.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/session_context_projector.dart';
import 'package:ai_chat/services/session_context_service.dart';
import 'package:ai_chat/services/session_summary_service.dart';
import 'package:ai_chat/services/tool_policy_service.dart';
import 'package:ai_chat/services/turn_harness.dart';
import 'package:ai_chat/services/turn_verifier.dart';
import 'package:ai_chat/services/tool_call_service.dart';
import 'package:ai_chat/tools/core/tool_runtime_registry.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/services/transcript_builder_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ai_chat/tools/handlers/update_assistant_personality_tool_handler.dart';


import 'turn_harness_test_support.dart';

void main() {
  group('TurnHarness', () {
    test('pauses turn when tool requires confirmation', () async {
      final eventRepository = InMemoryChatEventRepository();
      final turnRepository = InMemoryChatTurnRepository();
      final turn = ChatTurn(
        id: 2,
        groupId: 1,
        status: ChatTurnStatus.running,
        userInput: '提醒我明晚交周报',
      );
      await turnRepository.createTurn(turn);

      final harness = TurnHarness(
        plannerService: FakePlannerService([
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
        turnVerifier: AlwaysStopVerifier(),
        toolCallService: FakeToolCallService(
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
        chatStorage: NoopChatStorage(),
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


    test('resume after confirmation does not append duplicate started event',
        () async {
      final eventRepository = InMemoryChatEventRepository();
      final turnRepository = InMemoryChatTurnRepository();
      final turn = ChatTurn(
        id: 33,
        groupId: 1,
        status: ChatTurnStatus.awaitingToolConfirmation,
        userInput: '确认后执行',
      );
      await turnRepository.createTurn(turn);

      final harness = TurnHarness(
        plannerService: NativeDecisionPlannerService([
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
        turnVerifier: AlwaysStopVerifier(),
        toolCallService: FakeToolCallService(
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
        chatStorage: NoopChatStorage(),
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


    test(
        'resumes awaiting confirmation turn, executes tool, then completes with terminal answer',
        () async {
      final eventRepository = InMemoryChatEventRepository();
      final turnRepository = InMemoryChatTurnRepository();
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
        plannerService: FakePlannerService([
          const AgentAction.respond('工具执行后给出最终回答'),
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
        chatStorage: NoopChatStorage(),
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
      final policy = await createToolPolicyService();
      await policy.saveExecutionMode(ToolExecutionMode.balanced);
      final turns = InMemoryChatTurnRepository();
      final steps = InMemoryChatTurnStepRepository();
      final events = InMemoryChatEventRepository();
      final storage = NoopChatStorage();
      final turnId = await turns.createTurn(ChatTurn(
        groupId: groupId,
        status: ChatTurnStatus.running,
        userInput: '以后说话可爱一点',
      ));
      final turn = (await turns.getTurn(turnId))!;

      TurnHarness harness(AgentAction action) => TurnHarness(
            plannerService: FakePlannerService([action]),
            turnRepository: turns,
            turnStepRepository: steps,
            eventRepository: events,
            transcriptBuilderService:
                TranscriptBuilderService(eventRepository: events),
            turnVerifier: AlwaysStopVerifier(),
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
      final eventRepository = InMemoryChatEventRepository();
      final turnRepository = InMemoryChatTurnRepository();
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
        plannerService: FakePlannerService([
          const AgentAction.respond('工具执行后给出最终回答'),
        ]),
        turnRepository: turnRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: TurnVerifier(),
        toolCallService: FakeToolCallService(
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
        chatStorage: NoopChatStorage(),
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
      final eventRepository = InMemoryChatEventRepository();
      final turnRepository = InMemoryChatTurnRepository();
      final llm = NoopBaseLLM();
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
        plannerService: FakePlannerService([
          const AgentAction.respond('工具执行后给出最终回答'),
        ]),
        turnRepository: turnRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: TurnVerifier(),
        toolCallService: FakeToolCallService(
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
        limits: const AgentLoopLimits(maxIterations: 2),
        chatStorage: NoopChatStorage(),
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
        final turns = InMemoryChatTurnRepository();
        final steps = InMemoryChatTurnStepRepository();
        final events = InMemoryChatEventRepository();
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
        final storage = NoopChatStorage();
        SharedPreferences.setMockInitialValues({});
        final settings = AppSettingsRepository(
          await SharedPreferences.getInstance(),
          localDefaultsLoader: () async => null,
        );
        final handler = FixtureToolHandler(
          invocation.toolName,
          (_) => throw StateError('Stopped tool should not execute'),
          explicitApproval: explicit,
        );
        final harness = TurnHarness(
          plannerService: FakePlannerService([]),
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
      final eventRepository = InMemoryChatEventRepository();
      final turnRepository = InMemoryChatTurnRepository();
      final stepRepository = InMemoryChatTurnStepRepository();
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
        plannerService: FakePlannerService([
          const AgentAction.respond('工具执行后给出最终回答'),
        ]),
        turnRepository: turnRepository,
        turnStepRepository: stepRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: TurnVerifier(),
        toolCallService: FakeToolCallService(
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
        chatStorage: NoopChatStorage(),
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
      final eventRepository = InMemoryChatEventRepository();
      final turnRepository = InMemoryChatTurnRepository();
      final stepRepository = InMemoryChatTurnStepRepository();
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
        plannerService: FakePlannerService(const []),
        turnRepository: turnRepository,
        turnStepRepository: stepRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: AlwaysStopVerifier(),
        toolCallService: ThrowingToolCallService(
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
        chatStorage: NoopChatStorage(),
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
      final eventRepository = InMemoryChatEventRepository();
      final turnRepository = InMemoryChatTurnRepository();
      final stepRepository = InMemoryChatTurnStepRepository();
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
        plannerService: FakePlannerService(const []),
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
        chatStorage: NoopChatStorage(),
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
        plannerService: FakePlannerService(const []),
        turnRepository: InMemoryChatTurnRepository(),
        eventRepository: InMemoryChatEventRepository(),
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: InMemoryChatEventRepository(),
        ),
        turnVerifier: AlwaysStopVerifier(),
        toolCallService: FakeToolCallService(
          executeResult: const ToolPreparationResult.noTool(),
        ),
        chatStorage: NoopChatStorage(),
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


    test('pauses on a later tool after an earlier tool already succeeded',
        () async {
      final eventRepository = InMemoryChatEventRepository();
      final turnRepository = InMemoryChatTurnRepository();
      final turn = ChatTurn(
        id: 6,
        groupId: 1,
        status: ChatTurnStatus.running,
        userInput: '先搜数据库版本，再帮我创建提醒',
      );
      await turnRepository.createTurn(turn);

      final harness = TurnHarness(
        plannerService: FakePlannerService([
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

  });
}
