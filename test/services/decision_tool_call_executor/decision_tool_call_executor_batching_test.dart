import 'dart:async';

import 'package:ai_chat/models/agent/agent_loop_limits.dart';
import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/agent/model_tool_call.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/tool/tool_definition.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/decision_tool_call_executor.dart';
import 'package:flutter_test/flutter_test.dart';

import 'decision_tool_call_executor_test_support.dart';

void main() {
  group('DefaultDecisionToolCallExecutor', () {
    test('a parallel batch uses only the remaining tool allowance', () async {
      final turns = FakeChatTurnRepository();
      final steps = createInMemoryTurnStepRepository();
      final turnId = await turns.createTurn(ChatTurn(
        groupId: 1,
        status: ChatTurnStatus.running,
        userInput: '检查资料',
        toolCallCount: 2,
      ));
      final service = TrackingToolCallService(
        definitionsByName: const {
          'Read': ToolDefinition(name: 'Read', isConcurrencySafe: true),
        },
        handlersByKey: {'a': () => delayedSuccess('Read', 'a')},
      );
      final executor = DefaultDecisionToolCallExecutor(
        turnRepository: turns,
        stepRepository: steps,
        eventRepository: TrackingChatEventRepository(),
        toolCallService: service,
        limits: const AgentLoopLimits(maxToolCallsPerTurn: 3),
      );

      final updates = await executor
          .executeDecisionToolCalls(
            turn: (await turns.getTurn(turnId))!,
            decision: ModelTurnDecision(
              toolCalls: [
                for (final (sequence, key) in ['a', 'b', 'c'].indexed)
                  ModelToolCall(
                    toolName: 'Read',
                    arguments: {'file_path': key},
                    providerCallId: key,
                    sequence: sequence,
                  ),
              ],
              assistantMessage: null,
              providerState: const {},
              isTerminal: false,
            ),
            config: ChatConfig(systemPrompt: ''),
            consecutiveFailures: 0,
          )
          .toList();

      expect(service.executedKeys, ['a']);
      expect((await turns.getTurn(turnId))!.toolCallCount, 3);
      expect(updates.last.summary!.executedToolCount, 1);
      final ledger = await steps.listSteps(turnId);
      expect(ledger.map((step) => step.providerCallId), ['a', 'b', 'c']);
      expect(ledger.map((step) => step.status), [
        ChatTurnStepStatus.completed,
        ChatTurnStepStatus.skipped,
        ChatTurnStepStatus.skipped,
      ]);
      expect(ledger.skip(1).map((step) => step.resultJson?['reason']),
          everyElement('max_tool_calls_reached'));
      final receipts = updates
          .map((update) => update.event)
          .whereType<ChatEvent>()
          .where((event) =>
              event.eventType == ChatEventType.toolResult ||
              event.eventType == ChatEventType.toolError);
      expect(receipts.map((event) => event.payloadJson?['providerCallId']),
          ['a', 'b', 'c']);
    });

    test('limits concurrent execution within one concurrency-safe batch',
        () async {
      final turnRepository = FakeChatTurnRepository();
      final stepRepository = createInMemoryTurnStepRepository();
      final eventRepository = TrackingChatEventRepository();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 1,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '并发读取',
        ),
      );
      await eventRepository.appendTurnStatus(
        turnId: turnId,
        groupId: 1,
        content: 'continued',
        continuedFromMessageId: 73,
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
          'a.txt': () => delayedSuccess('Read', 'a.txt'),
          'b.txt': () => delayedSuccess('Read', 'b.txt'),
          'c.txt': () => delayedSuccess('Read', 'c.txt'),
          'd.txt': () => delayedSuccess('Read', 'd.txt'),
          'e.txt': () => delayedSuccess('Read', 'e.txt'),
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

      final updates = await executor
          .executeDecisionToolCalls(
            turn: turn,
            decision: ModelTurnDecision(
              toolCalls:
                  readCalls(['a.txt', 'b.txt', 'c.txt', 'd.txt', 'e.txt']),
              assistantMessage: null,
              providerState: const {'response_id': 'resp_parallel'},
              isTerminal: false,
            ),
            config: ChatConfig(systemPrompt: ''),
            consecutiveFailures: 0,
          )
          .toList();

      final summary = updates.last.summary!;
      expect(toolCallService.maxActiveInvocations, 2);
      expect(eventRepository.reads, 1);
      final batch = toolCallService.contexts.values.first;
      expect(toolCallService.contexts.values, everyElement(same(batch)));
      expect(batch, hasLength(1),
          reason: 'queued calls see no sibling results');
      expect(ChatEvent.firstInputMessageId(batch, 1), 73);
      expect(batch.clear, throwsUnsupportedError);
      expect(toolCallService.executedKeys,
          ['a.txt', 'b.txt', 'c.txt', 'd.txt', 'e.txt']);
      expect(summary.executedToolCount, 5);
      expect(summary.shouldStopFurtherExecution, isFalse);
      final steps = await stepRepository.listSteps(turnId);
      expect(steps, hasLength(5));
      expect(
        steps.every((step) => step.status == ChatTurnStepStatus.completed),
        isTrue,
      );
    });

    test('waits for all tasks in a concurrent batch before stopping on failure',
        () async {
      final turnRepository = FakeChatTurnRepository();
      final stepRepository = createInMemoryTurnStepRepository();
      final eventRepository = TrackingChatEventRepository();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 2,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '批内失败',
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
          'ok-a.txt': () => delayedSuccess('Read', 'ok-a.txt',
              delay: const Duration(milliseconds: 35)),
          'bad.txt': () => delayedFailure('Read', 'bad.txt',
              delay: const Duration(milliseconds: 5)),
          'ok-c.txt': () => delayedSuccess('Read', 'ok-c.txt',
              delay: const Duration(milliseconds: 20)),
        },
      );
      final executor = DefaultDecisionToolCallExecutor(
        turnRepository: turnRepository,
        stepRepository: stepRepository,
        eventRepository: eventRepository,
        toolCallService: toolCallService,
        limits: const AgentLoopLimits(maxConsecutiveFailures: 1),
        maxConcurrentExecutions: 3,
      );

      final updates = await executor
          .executeDecisionToolCalls(
            turn: turn,
            decision: ModelTurnDecision(
              toolCalls: readCalls(['ok-a.txt', 'bad.txt', 'ok-c.txt']),
              assistantMessage: null,
              providerState: const {'response_id': 'resp_failure'},
              isTerminal: false,
            ),
            config: ChatConfig(systemPrompt: ''),
            consecutiveFailures: 0,
          )
          .toList();

      final summary = updates.last.summary!;
      expect(toolCallService.executedKeys, ['ok-a.txt', 'bad.txt', 'ok-c.txt']);
      expect(summary.executedToolCount, 3);
      expect(summary.consecutiveFailures, 0);
      expect((await turnRepository.getTurn(turnId))!.status,
          ChatTurnStatus.running);
      expect(summary.hasFailedStep, isTrue);
      expect(summary.shouldStopFurtherExecution, isTrue);
      final steps = await stepRepository.listSteps(turnId);
      expect(
        steps.map((step) => step.status).toList(),
        containsAll([
          ChatTurnStepStatus.completed,
          ChatTurnStepStatus.failed,
          ChatTurnStepStatus.completed,
        ]),
      );
      final eventTypes = updates
          .where((update) => update.event != null)
          .map((update) => update.event!.eventType)
          .toList();
      expect(
          eventTypes.where((type) => type == ChatEventType.toolResult).length,
          2);
      expect(eventTypes.where((type) => type == ChatEventType.toolError).length,
          1);
    });

    test('keeps write tools isolated between concurrent read batches',
        () async {
      final turnRepository = FakeChatTurnRepository();
      final stepRepository = createInMemoryTurnStepRepository();
      final eventRepository = TrackingChatEventRepository();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 3,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '读写混合',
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
          'Write': const ToolDefinition(
            name: 'Write',
            title: '写入文件',
            isConcurrencySafe: false,
          ),
        },
      );
      toolCallService.handlersByKey.addAll({
        'read-a.txt': () => toolCallService.pending('read-a.txt'),
        'read-b.txt': () => toolCallService.pending('read-b.txt'),
        'write-c.txt': () => toolCallService.pending('write-c.txt'),
        'read-d.txt': () => toolCallService.pending('read-d.txt'),
        'read-e.txt': () => toolCallService.pending('read-e.txt'),
      });
      final executor = DefaultDecisionToolCallExecutor(
        turnRepository: turnRepository,
        stepRepository: stepRepository,
        eventRepository: eventRepository,
        toolCallService: toolCallService,
        limits: const AgentLoopLimits(),
        maxConcurrentExecutions: 10,
      );

      final collected = <DecisionToolExecutionUpdate>[];
      final done = Completer<void>();
      executor
          .executeDecisionToolCalls(
            turn: turn,
            decision: const ModelTurnDecision(
              toolCalls: [
                ModelToolCall(
                  toolName: 'Read',
                  arguments: {'file_path': 'read-a.txt'},
                  sequence: 1,
                ),
                ModelToolCall(
                  toolName: 'Read',
                  arguments: {'file_path': 'read-b.txt'},
                  sequence: 2,
                ),
                ModelToolCall(
                  toolName: 'Write',
                  arguments: {'file_path': 'write-c.txt', 'content': 'x'},
                  sequence: 3,
                ),
                ModelToolCall(
                  toolName: 'Read',
                  arguments: {'file_path': 'read-d.txt'},
                  sequence: 4,
                ),
                ModelToolCall(
                  toolName: 'Read',
                  arguments: {'file_path': 'read-e.txt'},
                  sequence: 5,
                ),
              ],
              assistantMessage: null,
              providerState: {'response_id': 'resp_mixed'},
              isTerminal: false,
            ),
            config: ChatConfig(systemPrompt: ''),
            consecutiveFailures: 0,
          )
          .listen(
            collected.add,
            onError: done.completeError,
            onDone: done.complete,
          );

      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(toolCallService.startedKeys, ['read-a.txt', 'read-b.txt']);

      toolCallService.completePending('read-a.txt');
      toolCallService.completePending('read-b.txt');
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(toolCallService.startedKeys,
          ['read-a.txt', 'read-b.txt', 'write-c.txt']);

      toolCallService.completePending('write-c.txt');
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(toolCallService.startedKeys, [
        'read-a.txt',
        'read-b.txt',
        'write-c.txt',
        'read-d.txt',
        'read-e.txt',
      ]);

      toolCallService.completePending('read-d.txt');
      toolCallService.completePending('read-e.txt');
      await done.future;

      final summary = collected.last.summary!;
      expect(summary.executedToolCount, 5);
      expect(eventRepository.reads, 3,
          reason: 'two read batches and one write');
      Iterable<String?> previousResults(String key) =>
          toolCallService.contexts[key]!
              .where((event) => event.eventType == ChatEventType.toolResult)
              .map((event) => event.content);
      expect(previousResults('read-a.txt'), isEmpty);
      expect(previousResults('write-c.txt'),
          unorderedEquals(['read-a.txt done', 'read-b.txt done']));
      for (final key in ['read-d.txt', 'read-e.txt']) {
        expect(previousResults(key).last, 'write-c.txt done');
      }
      expect(summary.shouldStopFurtherExecution, isFalse);
      final steps = await stepRepository.listSteps(turnId);
      expect(
        steps.every((step) => step.status == ChatTurnStepStatus.completed),
        isTrue,
      );
    });

    test('skips later batches after a concurrent batch finishes with failure',
        () async {
      final turnRepository = FakeChatTurnRepository();
      final stepRepository = createInMemoryTurnStepRepository();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 4,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '失败后停止后续批次',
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
          'Write': const ToolDefinition(
            name: 'Write',
            title: '写入文件',
            isConcurrencySafe: false,
          ),
        },
        handlersByKey: {
          'ok.txt': () => delayedSuccess('Read', 'ok.txt',
              delay: const Duration(milliseconds: 20)),
          'bad.txt': () => delayedFailure('Read', 'bad.txt',
              delay: const Duration(milliseconds: 5)),
          'write-later.txt': () => delayedSuccess('Write', 'write-later.txt'),
        },
      );
      final executor = DefaultDecisionToolCallExecutor(
        turnRepository: turnRepository,
        stepRepository: stepRepository,
        eventRepository: TrackingChatEventRepository(),
        toolCallService: toolCallService,
        limits: const AgentLoopLimits(),
        maxConcurrentExecutions: 2,
      );

      final updates = await executor
          .executeDecisionToolCalls(
            turn: turn,
            decision: const ModelTurnDecision(
              toolCalls: [
                ModelToolCall(
                  toolName: 'Read',
                  arguments: {'file_path': 'ok.txt'},
                  sequence: 1,
                ),
                ModelToolCall(
                  toolName: 'Read',
                  arguments: {'file_path': 'bad.txt'},
                  sequence: 2,
                ),
                ModelToolCall(
                  toolName: 'Write',
                  arguments: {'file_path': 'write-later.txt', 'content': 'x'},
                  sequence: 3,
                ),
              ],
              assistantMessage: null,
              providerState: {'response_id': 'resp_stop'},
              isTerminal: false,
            ),
            config: ChatConfig(systemPrompt: ''),
            consecutiveFailures: 0,
          )
          .toList();

      final summary = updates.last.summary!;
      expect(toolCallService.executedKeys, ['ok.txt', 'bad.txt']);
      expect(summary.executedToolCount, 2);
      expect(summary.hasFailedStep, isTrue);
      expect(summary.shouldStopFurtherExecution, isTrue);
      final steps = await stepRepository.listSteps(turnId);
      expect(steps, hasLength(3));
      expect(steps.last.status, ChatTurnStepStatus.skipped);
      expect(steps.last.resultJson?['reason'], 'earlier_tool_failed');
    });
  });
}
