import 'dart:async';

import 'package:ai_chat/models/agent/agent_loop_limits.dart';
import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/agent/model_tool_call.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/chat/send_message_request.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/tool/tool_definition.dart';
import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/decision_tool_call_executor.dart';
import 'package:ai_chat/services/follow_up_dispatch_queue.dart';
import 'package:ai_chat/services/tool_call_service.dart';
import 'package:flutter_test/flutter_test.dart';

import 'decision_tool_call_executor_test_support.dart';

void main() {
  group('DefaultDecisionToolCallExecutor', () {
    test('only independent local reads can precede a question checkpoint',
        () async {
      final turns = FakeChatTurnRepository();
      final steps = createInMemoryTurnStepRepository();
      final turnId = await turns.createTurn(ChatTurn(
        groupId: 1,
        status: ChatTurnStatus.running,
        userInput: '检查文档',
      ));
      final service = TrackingToolCallService(
        definitionsByName: const {
          'guarded': ToolDefinition(
            name: 'guarded',
            isConcurrencySafe: true,
            requiresConfirmation: true,
            canReadAlongsideQuestion: true,
          ),
        },
        handlersByKey: {
          'a': () => delayedSuccess('Read', 'a'),
          'b': () => delayedSuccess('Read', 'b'),
        },
      );
      final executor = DefaultDecisionToolCallExecutor(
        turnRepository: turns,
        stepRepository: steps,
        eventRepository: TrackingChatEventRepository(),
        toolCallService: service,
        limits: const AgentLoopLimits(),
      );
      final reads = readCalls(['a', 'b']);
      for (final name in ['web_search', 'guarded', 'Write', 'unknown']) {
        final batches = executor.debugBuildExecutionBatches([
          askQuestionToolCall,
          ModelToolCall(toolName: name, arguments: const {}, sequence: 1),
          reads.last,
        ]);
        expect(batches.first.toolCalls, [askQuestionToolCall]);
      }
      expect(
          executor
              .debugBuildExecutionBatches([askQuestionToolCall, reads.last])
              .first
              .toolCalls,
          [askQuestionToolCall],
          reason: 'never cross a filtered call');
      final updates = await executor
          .executeDecisionToolCalls(
            turn: (await turns.getTurn(turnId))!,
            decision: ModelTurnDecision(
              toolCalls: [askQuestionToolCall, ...reads],
              assistantMessage: null,
              providerState: const {},
              isTerminal: false,
            ),
            config: ChatConfig(systemPrompt: ''),
            consecutiveFailures: 0,
          )
          .toList();
      expect(service.maxActiveInvocations, 2);
      expect(updates.last.summary!.enteredAwaitingUserInteraction, isTrue);
      expect(
          updates.map((update) => update.event?.eventType),
          containsAllInOrder([
            ChatEventType.toolResult,
            ChatEventType.toolResult,
            ChatEventType.assistantQuestionPrompt,
          ]));
    });

    test('stop during independent reads never opens a pending form', () async {
      final turns = FakeChatTurnRepository();
      final events = TrackingChatEventRepository();
      final turnId = await turns.createTurn(ChatTurn(
        groupId: 1,
        status: ChatTurnStatus.running,
        userInput: '检查文档',
      ));
      final started = Completer<void>();
      final service = TrackingToolCallService(definitionsByName: {});
      service.handlersByKey['a'] = () {
        started.complete();
        return service.pending('a');
      };
      final executor = DefaultDecisionToolCallExecutor(
        turnRepository: turns,
        stepRepository: createInMemoryTurnStepRepository(),
        eventRepository: events,
        toolCallService: service,
        maxConcurrentExecutions: 1,
        limits: const AgentLoopLimits(),
      );
      final runs = AgentRunManager();
      final run = runs.start(
          groupId: 1,
          execute: (run) async {
            run.bindTurn(turnId);
            await executor
                .executeDecisionToolCalls(
                  turn: (await turns.getTurn(turnId))!,
                  decision: ModelTurnDecision(
                    toolCalls: [
                      askQuestionToolCall,
                      ...readCalls(['a', 'b'])
                    ],
                    assistantMessage: null,
                    providerState: const {},
                    isTerminal: false,
                  ),
                  config: ChatConfig(systemPrompt: '', run: run),
                  consecutiveFailures: 0,
                )
                .drain<void>();
            return AgentRunOutcome.completed;
          })!;
      await started.future.timeout(const Duration(seconds: 3));
      runs.cancel(run.runId);
      service.completePending('a');
      expect(await run.done, AgentRunOutcome.cancelled);
      expect(service.startedKeys, ['a']);
      expect(
          events.events.where((e) => e.eventType == ChatEventType.toolResult),
          hasLength(1));
      expect(
          events.events.where(
              (e) => e.eventType == ChatEventType.assistantQuestionPrompt),
          isEmpty);
      expect((await turns.getTurn(turnId))!.status, ChatTurnStatus.running);
    });

    test('a runtime permission change cannot grant a read or erase the form',
        () async {
      final turns = FakeChatTurnRepository();
      final steps = createInMemoryTurnStepRepository();
      final turnId = await turns.createTurn(ChatTurn(
        groupId: 1,
        status: ChatTurnStatus.running,
        userInput: '检查文档',
      ));
      final service = TrackingToolCallService(
        definitionsByName: {},
        announceStart: false,
        handlersByKey: {
          'a': () async => const ToolPreparationResult(
                toolInvocation: ToolInvocation(
                  toolName: 'Read',
                  arguments: {'file_path': 'a'},
                  status: ToolInvocationStatus.awaitingConfirmation,
                  summary: '待确认',
                  requiresConfirmation: true,
                ),
                toolResult: null,
              ),
        },
      );
      final executor = DefaultDecisionToolCallExecutor(
        turnRepository: turns,
        stepRepository: steps,
        eventRepository: TrackingChatEventRepository(),
        toolCallService: service,
        limits: const AgentLoopLimits(maxConsecutiveFailures: 1),
      );
      final updates = await executor
          .executeDecisionToolCalls(
            turn: (await turns.getTurn(turnId))!,
            decision: ModelTurnDecision(
              toolCalls: [
                askQuestionToolCall,
                ...readCalls(['a'])
              ],
              assistantMessage: null,
              providerState: const {},
              isTerminal: false,
            ),
            config: ChatConfig(systemPrompt: ''),
            consecutiveFailures: 0,
          )
          .toList();
      final ledger = await steps.listSteps(turnId);
      expect(ledger.first.status, ChatTurnStepStatus.skipped);
      expect(ledger.first.resultJson?['reason'], 'requires_confirmation');
      expect(ledger.last.status, ChatTurnStepStatus.planned);
      expect(updates.last.summary!.enteredAwaitingUserInteraction, isTrue);
      expect(updates.map((update) => update.event?.eventType),
          isNot(contains(ChatEventType.toolExecutionStarted)));
      expect((await turns.getTurn(turnId))!.status,
          ChatTurnStatus.awaitingUserInteraction);
    });

    test('a steer during step allocation closes the singleton in place',
        () async {
      final turns = FakeChatTurnRepository();
      final steps = createInMemoryTurnStepRepository();
      final id = await turns.createTurn(ChatTurn(
        groupId: 1,
        status: ChatTurnStatus.running,
        userInput: '写下草稿',
      ));
      final stepId = await steps.createStep(ChatTurnStep(
        turnId: id,
        stepIndex: 1,
        providerCallId: 'save',
        toolName: 'Write',
        toolArgsJson: const {},
        status: ChatTurnStepStatus.planned,
      ));
      final service = TrackingToolCallService(definitionsByName: {});
      final executor = DefaultDecisionToolCallExecutor(
        turnRepository: turns,
        stepRepository: steps,
        eventRepository: TrackingChatEventRepository(),
        toolCallService: service,
        hasWaitingSteer: (groupId) => groupId == 1,
        limits: const AgentLoopLimits(),
      );
      final updates = await executor
          .executeDecisionToolCalls(
            turn: (await turns.getTurn(id))!,
            sharedStepId: stepId,
            decision: const ModelTurnDecision(
              toolCalls: [
                ModelToolCall(
                    providerCallId: 'save',
                    toolName: 'Write',
                    arguments: {},
                    sequence: 0),
              ],
              assistantMessage: null,
              providerState: {},
              isTerminal: false,
            ),
            config: ChatConfig(systemPrompt: ''),
            consecutiveFailures: 0,
          )
          .toList();
      expect(service.startedKeys, isEmpty);
      expect(updates.last.summary!.executedToolCount, 0);
      expect(updates.first.event!.payloadJson?['stepId'], stepId);
      final skipped = (await steps.listSteps(id)).single;
      expect(skipped.status, ChatTurnStepStatus.skipped);
      expect(skipped.resultJson?['reason'], 'pending_user_input');
    });

    for (final withdrawn in [false, true]) {
      test(
          'a promoted steer lets active reads finish before the next slot '
          '(withdrawn: $withdrawn)', () async {
        final turns = FakeChatTurnRepository();
        final steps = createInMemoryTurnStepRepository();
        final queue = FollowUpDispatchQueue();
        final id = await turns.createTurn(ChatTurn(
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '检查记录',
        ));
        final bothStarted = Completer<void>();
        var started = 0;
        final service = TrackingToolCallService(definitionsByName: {});
        for (final key in ['a', 'b']) {
          service.handlersByKey[key] = () {
            if (++started == 2) bothStarted.complete();
            return service.pending(key);
          };
        }
        service.handlersByKey['c'] = () => delayedSuccess('Read', 'c');
        service.handlersByKey['write'] = () => delayedSuccess('Write', 'write');
        final executor = DefaultDecisionToolCallExecutor(
          turnRepository: turns,
          stepRepository: steps,
          eventRepository: TrackingChatEventRepository(),
          toolCallService: service,
          hasWaitingSteer: queue.hasWaitingSteer,
          limits: const AgentLoopLimits(maxConsecutiveFailures: 1),
          maxConcurrentExecutions: 2,
        );
        const keys = ['a', 'b', 'c', 'write'];
        final pending = executor
            .executeDecisionToolCalls(
              turn: (await turns.getTurn(id))!,
              decision: ModelTurnDecision(
                toolCalls: [
                  for (final (index, key) in keys.indexed)
                    ModelToolCall(
                      providerCallId: key,
                      toolName: key == 'write' ? 'Write' : 'Read',
                      arguments: {'file_path': key},
                      sequence: index,
                    ),
                ],
                assistantMessage: null,
                providerState: const {'response_id': 'response'},
                isTerminal: false,
              ),
              config: ChatConfig(systemPrompt: ''),
              consecutiveFailures: 0,
            )
            .toList();
        await bothStarted.future.timeout(const Duration(seconds: 3));
        queue.enqueue(
          groupId: 2,
          request: const SendMessageRequest(text: '不同会话'),
        );
        for (final text in ['下轮再问', '先不用写']) {
          queue.enqueue(
            groupId: 1,
            request: SendMessageRequest(
                text: text, dispatchMode: SendMessageDispatchMode.queue),
          );
        }
        final entries = queue.entriesForGroup(1);
        expect(queue.promote(entries.last), isTrue);
        service.completePending('a');
        await Future<void>.delayed(Duration.zero);
        expect(service.startedKeys, ['a', 'b']);
        if (withdrawn) queue.withdraw(entries.last);
        service.completePending('b');
        final updates = await pending;
        final summary = updates.last.summary!;
        final count = withdrawn ? 4 : 2;
        expect(summary.executedToolCount, count);
        expect(summary.shouldStopFurtherExecution, !withdrawn);
        expect(summary.hasFailedStep, isFalse);
        expect(summary.consecutiveFailures, 0);
        expect(service.startedKeys, keys.take(count));
        expect((await turns.getTurn(id))!.toolCallCount, count);
        expect(entries.first.stage, FollowUpStage.queued);
        expect(entries.last.stage,
            withdrawn ? FollowUpStage.cancelled : FollowUpStage.waiting);
        final ledger = await steps.listSteps(id);
        expect(ledger.map((step) => step.providerCallId), keys);
        expect(ledger.map((step) => step.providerResponseId),
            everyElement('response'));
        expect(ledger.take(count).map((step) => step.status),
            everyElement(ChatTurnStepStatus.completed));
        final skipped = updates
            .map((u) => u.event)
            .whereType<ChatEvent>()
            .where((e) => e.eventType == ChatEventType.toolError);
        expect(skipped.map((e) => e.payloadJson?['providerCallId']),
            keys.skip(count));
        expect(skipped.map((e) => e.payloadJson?['stepId']),
            ledger.skip(count).map((step) => step.id));
        for (final step in ledger.skip(count)) {
          expect(step.status, ChatTurnStepStatus.skipped);
          expect(step.errorCode, 'tool_not_executed');
          expect(step.resultJson?['reason'], 'pending_user_input');
        }
      });
    }

    for (final asking in [true, false]) {
      test('a steer never overrides a started checkpoint (question: $asking)',
          () async {
        final turns = FakeChatTurnRepository();
        final steps = createInMemoryTurnStepRepository();
        final queue = FollowUpDispatchQueue();
        final id = await turns.createTurn(ChatTurn(
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '整理记录',
        ));
        final service = TrackingToolCallService(
          definitionsByName: {},
          announceStart: asking,
          handlersByKey: {
            'a': () async {
              queue.enqueue(
                  groupId: 1, request: const SendMessageRequest(text: '换成列表'));
              if (asking) return delayedSuccess('Read', 'a');
              return const ToolPreparationResult(
                toolInvocation: ToolInvocation(
                  toolName: 'Write',
                  arguments: {'file_path': 'a'},
                  status: ToolInvocationStatus.awaitingConfirmation,
                  summary: '待确认',
                  requiresConfirmation: true,
                ),
                toolResult: null,
              );
            },
          },
        );
        final executor = DefaultDecisionToolCallExecutor(
          turnRepository: turns,
          stepRepository: steps,
          eventRepository: TrackingChatEventRepository(),
          toolCallService: service,
          hasWaitingSteer: queue.hasWaitingSteer,
          limits: const AgentLoopLimits(),
        );
        final updates = await executor
            .executeDecisionToolCalls(
              turn: (await turns.getTurn(id))!,
              decision: ModelTurnDecision(
                toolCalls: [
                  if (asking) askQuestionToolCall,
                  ModelToolCall(
                    providerCallId: 'a',
                    toolName: asking ? 'Read' : 'Write',
                    arguments: const {'file_path': 'a'},
                    sequence: 1,
                  ),
                  const ModelToolCall(
                    providerCallId: 'b',
                    toolName: 'Write',
                    arguments: {'file_path': 'b'},
                    sequence: 2,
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
        expect(updates.last.summary!.enteredAwaitingUserInteraction, asking);
        expect(updates.last.summary!.enteredAwaitingConfirmation, !asking);
        expect(queue.hasWaitingSteer(1), isTrue);
        expect(service.startedKeys, ['a']);
        final ledger = await steps.listSteps(id);
        expect(ledger[ledger.length - 2].status, ChatTurnStepStatus.planned);
        expect(ledger.last.status, ChatTurnStepStatus.skipped);
        expect(ledger.last.resultJson?['reason'],
            asking ? 'awaiting_user_input' : 'awaiting_confirmation');
        expect(updates.map((update) => update.event?.eventType),
            isNot(contains(ChatEventType.toolError)));
      });
    }

    for (final cancel in [false, true]) {
      test('rechecks stop and steer after loading a batch (stop: $cancel)',
          () async {
        final turns = FakeChatTurnRepository();
        final id = await turns.createTurn(ChatTurn(
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '检查文档',
        ));
        final events = TrackingChatEventRepository();
        final steps = createInMemoryTurnStepRepository();
        final tools = TrackingToolCallService(definitionsByName: {});
        var waiting = false;
        final executor = DefaultDecisionToolCallExecutor(
          turnRepository: turns,
          stepRepository: steps,
          eventRepository: events,
          toolCallService: tools,
          limits: const AgentLoopLimits(),
          hasWaitingSteer: (_) => waiting,
        );
        final runs = AgentRunManager();
        final run = runs.start(
            groupId: 1,
            execute: (run) async {
              run.bindTurn(id);
              events.onRead = () {
                if (cancel) {
                  runs.cancel(run.runId);
                } else {
                  waiting = true;
                }
              };
              final summary = await executor
                  .executeDecisionToolCalls(
                    turn: (await turns.getTurn(id))!,
                    decision: ModelTurnDecision(
                      toolCalls: readCalls(['first', 'second']),
                      assistantMessage: null,
                      providerState: const {},
                      isTerminal: false,
                    ),
                    config: ChatConfig(systemPrompt: '', run: run),
                    consecutiveFailures: 0,
                  )
                  .last;
              expect(summary.summary!.executedToolCount, 0);
              return AgentRunOutcome.completed;
            })!;
        expect(await run.done,
            cancel ? AgentRunOutcome.cancelled : AgentRunOutcome.completed);
        expect(events.reads, 1);
        expect(tools.startedKeys, isEmpty);
        expect(events.events.map((event) => event.eventType),
            isNot(contains(ChatEventType.toolExecutionStarted)));
        final skipped = await steps.listSteps(id);
        expect(skipped, hasLength(2));
        expect(skipped.map((step) => step.status),
            everyElement(ChatTurnStepStatus.skipped));
        expect(skipped.map((step) => step.resultJson?['reason']),
            everyElement(cancel ? 'turn_cancelled' : 'pending_user_input'));
      });
    }
  });
}
