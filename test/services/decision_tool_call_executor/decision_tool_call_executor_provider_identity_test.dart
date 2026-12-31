import 'package:ai_chat/models/agent/agent_loop_limits.dart';
import 'package:ai_chat/models/agent/model_tool_call.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/tool/tool_definition.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/decision_tool_call_executor.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/services/tool_call_service.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/services/tool_policy_service.dart';
import 'package:ai_chat/tools/core/tool_runtime_registry.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'decision_tool_call_executor_test_support.dart';

void main() {
  group('DefaultDecisionToolCallExecutor', () {
    test('only a matching planned local attempt supplies delegation metadata',
        () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final handler = RecordingExecutionHandler();
      final turns = FakeChatTurnRepository();
      final turnId = await turns.createTurn(ChatTurn(
        groupId: 1,
        status: ChatTurnStatus.running,
        userInput: '检查资料',
      ));
      final turn = (await turns.getTurn(turnId))!;
      final runs = AgentRunManager();
      final executor = DefaultDecisionToolCallExecutor(
        turnRepository: turns,
        eventRepository: TrackingChatEventRepository(),
        toolCallService: ToolCallService(
          toolExecutor: ToolExecutor(chatStorage: FakeChatStorage()),
          runtimeRegistry: ToolRuntimeRegistry(handlers: [handler]),
          toolPolicyService:
              ToolPolicyService(repository: AppSettingsRepository(prefs)),
        ),
        limits: const AgentLoopLimits(),
      );
      const model = LLMConfig(
          apiKey: '', apiUrl: 'https://primary.example.invalid', model: 'main');
      const side = LLMConfig(
          apiKey: '', apiUrl: 'https://side.example.invalid', model: 'side');

      Future<void> collect(ChatConfig config) => executor
          .executeDecisionToolCalls(
            turn: turn,
            decision: const ModelTurnDecision(
              toolCalls: [
                ModelToolCall(
                    toolName: 'observe_execution', arguments: {}, sequence: 0),
              ],
              assistantMessage: null,
              providerState: {},
              isTerminal: false,
            ),
            config: config,
            consecutiveFailures: 0,
          )
          .drain<void>();

      Future<AgentRun> attempt(
          int groupId, int boundTurnId, LLMConfig? config) async {
        final run = runs.start(
          groupId: groupId,
          execute: (run) async {
            run.bindTurn(boundTurnId);
            await collect(ChatConfig(
              systemPrompt: '',
              run: run,
              runtimeConfigOverride: config,
              sideRuntimeConfigOverride: side,
              promptLocale: PromptLocale.chinese,
            ));
            return AgentRunOutcome.completed;
          },
        )!;
        expect(await run.done, AgentRunOutcome.completed);
        return run;
      }

      final owner = await attempt(1, turnId, model);
      final verified = handler.contexts.single.localAgentExecution!;
      expect(verified.run, same(owner));
      expect(verified.turnId, turnId);
      expect(verified.model, same(model));
      expect(verified.locale, PromptLocale.chinese);

      await attempt(1, turnId + 1, model);
      await attempt(2, turnId, model);
      await attempt(1, turnId, null);
      await collect(
          ChatConfig(systemPrompt: '', sideRuntimeConfigOverride: side));
      expect(handler.contexts, hasLength(5));
      expect(handler.contexts.skip(1).map((c) => c.localAgentExecution),
          everyElement(isNull));
      expect(handler.contexts.map((c) => c.sideRuntimeConfigOverride),
          everyElement(same(side)));
    });

    test('preserves provider response id on concurrent assistant tool calls',
        () async {
      final turnRepository = FakeChatTurnRepository();
      final stepRepository = createInMemoryTurnStepRepository();
      final eventRepository = TrackingChatEventRepository();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 21,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '并发继续执行 provider tool loop',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;
      final toolCallService = TrackingToolCallService(
        definitionsByName: {
          'Read': const ToolDefinition(
            name: 'Read',
            title: '读取文件',
            isConcurrencySafe: true,
          ),
        },
        handlersByKey: {
          'alpha.txt': () => delayedSuccess('Read', 'alpha.txt'),
          'beta.txt': () => delayedSuccess('Read', 'beta.txt'),
        },
      );
      final executor = DefaultDecisionToolCallExecutor(
        turnRepository: turnRepository,
        stepRepository: stepRepository,
        eventRepository: eventRepository,
        toolCallService: toolCallService,
        limits: const AgentLoopLimits(),
        maxConcurrentExecutions: 2,
      );

      await executor
          .executeDecisionToolCalls(
            turn: turn,
            decision: const ModelTurnDecision(
              toolCalls: [
                ModelToolCall(
                  providerCallId: 'call_alpha',
                  toolName: 'Read',
                  arguments: {'file_path': 'alpha.txt'},
                  sequence: 1,
                ),
                ModelToolCall(
                  providerCallId: 'call_beta',
                  toolName: 'Read',
                  arguments: {'file_path': 'beta.txt'},
                  sequence: 2,
                ),
              ],
              assistantMessage: null,
              providerState: {'response_id': 'resp_parallel_calls'},
              isTerminal: false,
            ),
            config: ChatConfig(systemPrompt: ''),
            consecutiveFailures: 0,
          )
          .toList();

      final toolCallEvents = eventRepository.events
          .where((event) => event.eventType == ChatEventType.assistantToolCall)
          .toList(growable: false);
      expect(toolCallEvents, hasLength(2));
      expect(
        toolCallEvents
            .map((event) => event.payloadJson?['providerResponseId'])
            .toSet(),
        {'resp_parallel_calls'},
      );
      expect(
        toolCallEvents
            .map((event) => event.payloadJson?['providerCallId'])
            .toSet(),
        {'call_alpha', 'call_beta'},
      );
    });

    test('preserves provider call id from proposed to running and result',
        () async {
      final turnRepository = FakeChatTurnRepository();
      final stepRepository = createInMemoryTurnStepRepository();
      final eventRepository = TrackingChatEventRepository();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 22,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '检查 provider call id 贯穿',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;
      final toolCallService = TrackingToolCallService(
        definitionsByName: {
          'Read': const ToolDefinition(
            name: 'Read',
            title: '读取文件',
            isConcurrencySafe: true,
          ),
        },
        handlersByKey: {
          'alpha.txt': () => delayedSuccess('Read', 'alpha.txt'),
        },
      );
      final executor = DefaultDecisionToolCallExecutor(
        turnRepository: turnRepository,
        stepRepository: stepRepository,
        eventRepository: eventRepository,
        toolCallService: toolCallService,
        limits: const AgentLoopLimits(),
        maxConcurrentExecutions: 1,
      );

      await executor
          .executeDecisionToolCalls(
            turn: turn,
            decision: const ModelTurnDecision(
              toolCalls: [
                ModelToolCall(
                  providerCallId: 'call_alpha',
                  toolName: 'Read',
                  arguments: {'file_path': 'alpha.txt'},
                  sequence: 1,
                ),
              ],
              assistantMessage: null,
              providerState: {'response_id': 'resp_provider_call_chain'},
              isTerminal: false,
            ),
            config: ChatConfig(systemPrompt: ''),
            consecutiveFailures: 0,
          )
          .toList();

      final proposedEvents = eventRepository.events
          .where((event) => event.eventType == ChatEventType.assistantToolCall)
          .toList(growable: false);
      final runningEvents = eventRepository.events
          .where(
              (event) => event.eventType == ChatEventType.toolExecutionStarted)
          .toList(growable: false);
      final toolResultEvents = eventRepository.events
          .where((event) => event.eventType == ChatEventType.toolResult)
          .toList(growable: false);

      expect(proposedEvents, hasLength(1));
      expect(runningEvents, hasLength(1));
      expect(
        proposedEvents.single.payloadJson?['providerCallId'],
        'call_alpha',
      );
      expect(
        runningEvents.single.payloadJson?['providerCallId'],
        'call_alpha',
      );
      expect(toolResultEvents, hasLength(1));
      expect(
          toolResultEvents.single.payloadJson?['providerCallId'], 'call_alpha');
    });

    test(
        'emits tool execution started once even when service reports pre-start',
        () async {
      final turnRepository = FakeChatTurnRepository();
      final stepRepository = createInMemoryTurnStepRepository();
      final eventRepository = TrackingChatEventRepository();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 20,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '检查工具状态',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;
      final toolCallService = TrackingToolCallService(
        definitionsByName: {
          'Read': const ToolDefinition(
            name: 'Read',
            title: '读取文件',
            isConcurrencySafe: true,
          ),
        },
        handlersByKey: {
          'probe.txt': () => delayedSuccess('Read', 'probe.txt'),
        },
      );
      final executor = DefaultDecisionToolCallExecutor(
        turnRepository: turnRepository,
        stepRepository: stepRepository,
        eventRepository: eventRepository,
        toolCallService: toolCallService,
        limits: const AgentLoopLimits(),
        maxConcurrentExecutions: 1,
      );

      final updates = await executor
          .executeDecisionToolCalls(
            turn: turn,
            decision: ModelTurnDecision(
              toolCalls: readCalls(['probe.txt']),
              assistantMessage: null,
              providerState: const {'response_id': 'resp_started_once'},
              isTerminal: false,
            ),
            config: ChatConfig(systemPrompt: ''),
            consecutiveFailures: 0,
          )
          .toList();

      final startedEvents = updates
          .where((update) =>
              update.event?.eventType == ChatEventType.assistantToolCall)
          .toList();
      expect(startedEvents, hasLength(1));
    });
  });
}
