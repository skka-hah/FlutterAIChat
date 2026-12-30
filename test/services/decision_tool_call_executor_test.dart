import 'dart:async';

import 'package:ai_chat/models/agent/agent_loop_limits.dart';
import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/agent/model_tool_call.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat/send_message_request.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/interaction/ask_user_question_request.dart';
import 'package:ai_chat/models/interaction/ask_user_question_response.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/tool/tool_access_snapshot.dart';
import 'package:ai_chat/models/tool/tool_definition.dart';
import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/models/tool/tool_policy.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/repositories/chat_turn_step_repository.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/decision_tool_call_executor.dart';
import 'package:ai_chat/services/follow_up_dispatch_queue.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/services/tool_call_service.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/services/tool_policy_service.dart';
import 'package:ai_chat/storage/chat_storage.dart';
import 'package:ai_chat/tools/core/tool_argument_resolution.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/core/tool_handler.dart';
import 'package:ai_chat/tools/core/tool_runtime_registry.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('DefaultDecisionToolCallExecutor', () {
    const question = ModelToolCall(
      providerCallId: 'ask',
      toolName: 'ask_user_question',
      arguments: {
        'questions': [
          {'id': 'format', 'question': '请选择格式'},
        ],
      },
      sequence: 0,
    );

    test('a parallel batch uses only the remaining tool allowance', () async {
      final turns = _InMemoryChatTurnRepository();
      final steps = _InMemoryChatTurnStepRepository();
      final turnId = await turns.createTurn(ChatTurn(
        groupId: 1,
        status: ChatTurnStatus.running,
        userInput: '检查资料',
        toolCallCount: 2,
      ));
      final service = _TrackingToolCallService(
        definitionsByName: const {
          'Read': ToolDefinition(name: 'Read', isConcurrencySafe: true),
        },
        handlersByKey: {'a': () => _delayedSuccess('Read', 'a')},
      );
      final executor = DefaultDecisionToolCallExecutor(
        turnRepository: turns,
        stepRepository: steps,
        eventRepository: _InMemoryChatEventRepository(),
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

    test('only a matching planned local attempt supplies delegation metadata',
        () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final handler = _RecordingExecutionHandler();
      final turns = _InMemoryChatTurnRepository();
      final turnId = await turns.createTurn(ChatTurn(
        groupId: 1,
        status: ChatTurnStatus.running,
        userInput: '检查资料',
      ));
      final turn = (await turns.getTurn(turnId))!;
      final runs = AgentRunManager();
      final executor = DefaultDecisionToolCallExecutor(
        turnRepository: turns,
        eventRepository: _InMemoryChatEventRepository(),
        toolCallService: ToolCallService(
          toolExecutor: ToolExecutor(chatStorage: _NoopChatStorage()),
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

    test('only independent local reads can precede a question checkpoint',
        () async {
      final turns = _InMemoryChatTurnRepository();
      final steps = _InMemoryChatTurnStepRepository();
      final turnId = await turns.createTurn(ChatTurn(
        groupId: 1,
        status: ChatTurnStatus.running,
        userInput: '检查文档',
      ));
      final service = _TrackingToolCallService(
        definitionsByName: const {
          'guarded': ToolDefinition(
            name: 'guarded',
            isConcurrencySafe: true,
            requiresConfirmation: true,
            canReadAlongsideQuestion: true,
          ),
        },
        handlersByKey: {
          'a': () => _delayedSuccess('Read', 'a'),
          'b': () => _delayedSuccess('Read', 'b'),
        },
      );
      final executor = DefaultDecisionToolCallExecutor(
        turnRepository: turns,
        stepRepository: steps,
        eventRepository: _InMemoryChatEventRepository(),
        toolCallService: service,
        limits: const AgentLoopLimits(),
      );
      final reads = _readCalls(['a', 'b']);
      for (final name in ['web_search', 'guarded', 'Write', 'unknown']) {
        final batches = executor.debugBuildExecutionBatches([
          question,
          ModelToolCall(toolName: name, arguments: const {}, sequence: 1),
          reads.last,
        ]);
        expect(batches.first.toolCalls, [question]);
      }
      expect(
          executor
              .debugBuildExecutionBatches([question, reads.last])
              .first
              .toolCalls,
          [question],
          reason: 'never cross a filtered call');
      final updates = await executor
          .executeDecisionToolCalls(
            turn: (await turns.getTurn(turnId))!,
            decision: ModelTurnDecision(
              toolCalls: [question, ...reads],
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
      final turns = _InMemoryChatTurnRepository();
      final events = _InMemoryChatEventRepository();
      final turnId = await turns.createTurn(ChatTurn(
        groupId: 1,
        status: ChatTurnStatus.running,
        userInput: '检查文档',
      ));
      final started = Completer<void>();
      final service = _TrackingToolCallService(definitionsByName: {});
      service.handlersByKey['a'] = () {
        started.complete();
        return service.pending('a');
      };
      final executor = DefaultDecisionToolCallExecutor(
        turnRepository: turns,
        stepRepository: _InMemoryChatTurnStepRepository(),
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
                      question,
                      ..._readCalls(['a', 'b'])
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
      final turns = _InMemoryChatTurnRepository();
      final steps = _InMemoryChatTurnStepRepository();
      final turnId = await turns.createTurn(ChatTurn(
        groupId: 1,
        status: ChatTurnStatus.running,
        userInput: '检查文档',
      ));
      final service = _TrackingToolCallService(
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
        eventRepository: _InMemoryChatEventRepository(),
        toolCallService: service,
        limits: const AgentLoopLimits(maxConsecutiveFailures: 1),
      );
      final updates = await executor
          .executeDecisionToolCalls(
            turn: (await turns.getTurn(turnId))!,
            decision: ModelTurnDecision(
              toolCalls: [
                question,
                ..._readCalls(['a'])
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
      final turns = _InMemoryChatTurnRepository();
      final steps = _InMemoryChatTurnStepRepository();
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
      final service = _TrackingToolCallService(definitionsByName: {});
      final executor = DefaultDecisionToolCallExecutor(
        turnRepository: turns,
        stepRepository: steps,
        eventRepository: _InMemoryChatEventRepository(),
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
        final turns = _InMemoryChatTurnRepository();
        final steps = _InMemoryChatTurnStepRepository();
        final queue = FollowUpDispatchQueue();
        final id = await turns.createTurn(ChatTurn(
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '检查记录',
        ));
        final bothStarted = Completer<void>();
        var started = 0;
        final service = _TrackingToolCallService(definitionsByName: {});
        for (final key in ['a', 'b']) {
          service.handlersByKey[key] = () {
            if (++started == 2) bothStarted.complete();
            return service.pending(key);
          };
        }
        service.handlersByKey['c'] = () => _delayedSuccess('Read', 'c');
        service.handlersByKey['write'] =
            () => _delayedSuccess('Write', 'write');
        final executor = DefaultDecisionToolCallExecutor(
          turnRepository: turns,
          stepRepository: steps,
          eventRepository: _InMemoryChatEventRepository(),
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
        final turns = _InMemoryChatTurnRepository();
        final steps = _InMemoryChatTurnStepRepository();
        final queue = FollowUpDispatchQueue();
        final id = await turns.createTurn(ChatTurn(
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '整理记录',
        ));
        final service = _TrackingToolCallService(
          definitionsByName: {},
          announceStart: asking,
          handlersByKey: {
            'a': () async {
              queue.enqueue(
                  groupId: 1, request: const SendMessageRequest(text: '换成列表'));
              if (asking) return _delayedSuccess('Read', 'a');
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
          eventRepository: _InMemoryChatEventRepository(),
          toolCallService: service,
          hasWaitingSteer: queue.hasWaitingSteer,
          limits: const AgentLoopLimits(),
        );
        final updates = await executor
            .executeDecisionToolCalls(
              turn: (await turns.getTurn(id))!,
              decision: ModelTurnDecision(
                toolCalls: [
                  if (asking) question,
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
        final turns = _InMemoryChatTurnRepository();
        final id = await turns.createTurn(ChatTurn(
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '检查文档',
        ));
        final events = _InMemoryChatEventRepository();
        final steps = _InMemoryChatTurnStepRepository();
        final tools = _TrackingToolCallService(definitionsByName: {});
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
                      toolCalls: _readCalls(['first', 'second']),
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

    test('limits concurrent execution within one concurrency-safe batch',
        () async {
      final turnRepository = _InMemoryChatTurnRepository();
      final stepRepository = _InMemoryChatTurnStepRepository();
      final eventRepository = _InMemoryChatEventRepository();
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
      final toolCallService = _TrackingToolCallService(
        definitionsByName: {
          'Read': const ToolDefinition(
            name: 'Read',
            title: '读取文件',
            isConcurrencySafe: true,
          ),
        },
        handlersByKey: {
          'a.txt': () => _delayedSuccess('Read', 'a.txt'),
          'b.txt': () => _delayedSuccess('Read', 'b.txt'),
          'c.txt': () => _delayedSuccess('Read', 'c.txt'),
          'd.txt': () => _delayedSuccess('Read', 'd.txt'),
          'e.txt': () => _delayedSuccess('Read', 'e.txt'),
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
                  _readCalls(['a.txt', 'b.txt', 'c.txt', 'd.txt', 'e.txt']),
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
      final turnRepository = _InMemoryChatTurnRepository();
      final stepRepository = _InMemoryChatTurnStepRepository();
      final eventRepository = _InMemoryChatEventRepository();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 2,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '批内失败',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;
      final toolCallService = _TrackingToolCallService(
        definitionsByName: {
          'Read': const ToolDefinition(
            name: 'Read',
            title: '读取文件',
            isConcurrencySafe: true,
          ),
        },
        handlersByKey: {
          'ok-a.txt': () => _delayedSuccess('Read', 'ok-a.txt',
              delay: const Duration(milliseconds: 35)),
          'bad.txt': () => _delayedFailure('Read', 'bad.txt',
              delay: const Duration(milliseconds: 5)),
          'ok-c.txt': () => _delayedSuccess('Read', 'ok-c.txt',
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
              toolCalls: _readCalls(['ok-a.txt', 'bad.txt', 'ok-c.txt']),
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

    test('preserves provider response id on concurrent assistant tool calls',
        () async {
      final turnRepository = _InMemoryChatTurnRepository();
      final stepRepository = _InMemoryChatTurnStepRepository();
      final eventRepository = _InMemoryChatEventRepository();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 21,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '并发继续执行 provider tool loop',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;
      final toolCallService = _TrackingToolCallService(
        definitionsByName: {
          'Read': const ToolDefinition(
            name: 'Read',
            title: '读取文件',
            isConcurrencySafe: true,
          ),
        },
        handlersByKey: {
          'alpha.txt': () => _delayedSuccess('Read', 'alpha.txt'),
          'beta.txt': () => _delayedSuccess('Read', 'beta.txt'),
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
      final turnRepository = _InMemoryChatTurnRepository();
      final stepRepository = _InMemoryChatTurnStepRepository();
      final eventRepository = _InMemoryChatEventRepository();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 22,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '检查 provider call id 贯穿',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;
      final toolCallService = _TrackingToolCallService(
        definitionsByName: {
          'Read': const ToolDefinition(
            name: 'Read',
            title: '读取文件',
            isConcurrencySafe: true,
          ),
        },
        handlersByKey: {
          'alpha.txt': () => _delayedSuccess('Read', 'alpha.txt'),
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
      final turnRepository = _InMemoryChatTurnRepository();
      final stepRepository = _InMemoryChatTurnStepRepository();
      final eventRepository = _InMemoryChatEventRepository();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 20,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '检查工具状态',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;
      final toolCallService = _TrackingToolCallService(
        definitionsByName: {
          'Read': const ToolDefinition(
            name: 'Read',
            title: '读取文件',
            isConcurrencySafe: true,
          ),
        },
        handlersByKey: {
          'probe.txt': () => _delayedSuccess('Read', 'probe.txt'),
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
              toolCalls: _readCalls(['probe.txt']),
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

    test('keeps write tools isolated between concurrent read batches',
        () async {
      final turnRepository = _InMemoryChatTurnRepository();
      final stepRepository = _InMemoryChatTurnStepRepository();
      final eventRepository = _InMemoryChatEventRepository();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 3,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '读写混合',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;
      final toolCallService = _TrackingToolCallService(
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
      final turnRepository = _InMemoryChatTurnRepository();
      final stepRepository = _InMemoryChatTurnStepRepository();
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          id: 4,
          groupId: 1,
          status: ChatTurnStatus.running,
          userInput: '失败后停止后续批次',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;
      final toolCallService = _TrackingToolCallService(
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
          'ok.txt': () => _delayedSuccess('Read', 'ok.txt',
              delay: const Duration(milliseconds: 20)),
          'bad.txt': () => _delayedFailure('Read', 'bad.txt',
              delay: const Duration(milliseconds: 5)),
          'write-later.txt': () => _delayedSuccess('Write', 'write-later.txt'),
        },
      );
      final executor = DefaultDecisionToolCallExecutor(
        turnRepository: turnRepository,
        stepRepository: stepRepository,
        eventRepository: _InMemoryChatEventRepository(),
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

List<ModelToolCall> _readCalls(List<String> filePaths) {
  return [
    for (var index = 0; index < filePaths.length; index += 1)
      ModelToolCall(
        toolName: 'Read',
        arguments: {'file_path': filePaths[index]},
        sequence: index + 1,
      ),
  ];
}

Future<ToolPreparationResult> _delayedSuccess(
  String toolName,
  String key, {
  Duration delay = const Duration(milliseconds: 25),
}) async {
  await Future<void>.delayed(delay);
  return ToolPreparationResult(
    toolInvocation: ToolInvocation(
      toolName: toolName,
      arguments: {'file_path': key},
      status: ToolInvocationStatus.running,
      summary: '正在执行工具：$toolName',
      requiresConfirmation: false,
    ),
    toolResult: ToolResult(
      toolName: toolName,
      status: ToolExecutionStatus.success,
      summary: '$key ok',
      data: {'filePath': key},
    ),
  );
}

Future<ToolPreparationResult> _delayedFailure(
  String toolName,
  String key, {
  Duration delay = const Duration(milliseconds: 25),
}) async {
  await Future<void>.delayed(delay);
  return ToolPreparationResult(
    toolInvocation: ToolInvocation(
      toolName: toolName,
      arguments: {'file_path': key},
      status: ToolInvocationStatus.running,
      summary: '正在执行工具：$toolName',
      requiresConfirmation: false,
    ),
    toolResult: ToolResult(
      toolName: toolName,
      status: ToolExecutionStatus.failure,
      summary: '$key failed',
      errorMessage: 'failed_$key',
      data: {'filePath': key},
    ),
  );
}

class _RecordingExecutionHandler extends ToolHandler {
  final contexts = <ToolExecutionContext>[];

  @override
  ToolDefinition get definition =>
      const ToolDefinition(name: 'observe_execution');

  @override
  Future<ToolArgumentResolution> normalizeArguments({
    required Map<String, dynamic> rawArguments,
    required String userMessage,
    required List<ChatMessage> history,
    required DateTime now,
  }) async =>
      ToolArgumentResolution.valid(rawArguments);

  @override
  Future<ToolResult> execute(ToolExecutionContext context) async {
    contexts.add(context);
    return const ToolResult(
      toolName: 'observe_execution',
      status: ToolExecutionStatus.success,
      summary: 'Observed execution',
    );
  }
}

class _TrackingToolCallService extends ToolCallService {
  final bool announceStart;
  final Map<String, ToolDefinition> definitionsByName;
  final Map<String, Future<ToolPreparationResult> Function()> handlersByKey;
  final Map<String, Completer<ToolPreparationResult>> _pendingCompleters = {};
  final List<String> startedKeys = [];
  final List<String> executedKeys = [];
  final contexts = <String, List<ChatEvent>>{};
  int activeInvocations = 0;
  int maxActiveInvocations = 0;

  _TrackingToolCallService({
    this.announceStart = true,
    required this.definitionsByName,
    Map<String, Future<ToolPreparationResult> Function()>? handlersByKey,
  })  : handlersByKey = handlersByKey ?? {},
        super(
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
    final key =
        (invocation.arguments['file_path'] ?? invocation.arguments['url'])
            .toString();
    startedKeys.add(key);
    executedKeys.add(key);
    contexts[key] = currentTurnEvents;
    activeInvocations += 1;
    if (activeInvocations > maxActiveInvocations) {
      maxActiveInvocations = activeInvocations;
    }
    try {
      final handler = handlersByKey[key];
      if (handler == null) {
        throw StateError('Missing test handler for $key');
      }
      if (announceStart && onExecutionStarted != null) {
        await onExecutionStarted(
          invocation: invocation,
          toolAccess: ToolAccessSnapshot(
            definition: definitionsByName[invocation.toolName] ??
                ToolDefinition(
                  name: invocation.toolName,
                  title: invocation.toolName,
                ),
            executionDecision: ToolPolicyDecision.autoRun,
            executionPolicyLabel: 'auto_run',
            isVisibleToPlanner: true,
          ),
        );
      }
      final result = await handler();
      return ToolPreparationResult(
        toolInvocation: result.toolInvocation,
        toolAccess: result.toolAccess,
        toolResult: result.toolResult,
        executionStarted: announceStart && onExecutionStarted != null,
      );
    } finally {
      activeInvocations -= 1;
    }
  }

  Future<ToolPreparationResult> pending(String key) {
    final completer = Completer<ToolPreparationResult>();
    _pendingCompleters[key] = completer;
    return completer.future;
  }

  void completePending(String key) {
    final completer = _pendingCompleters.remove(key);
    if (completer == null || completer.isCompleted) {
      return;
    }
    completer.complete(
      ToolPreparationResult(
        toolInvocation: ToolInvocation(
          toolName: key.startsWith('write') ? 'Write' : 'Read',
          arguments: {'file_path': key},
          status: ToolInvocationStatus.running,
          summary: '正在执行工具：$key',
          requiresConfirmation: false,
        ),
        toolResult: ToolResult(
          toolName: key.startsWith('write') ? 'Write' : 'Read',
          status: ToolExecutionStatus.success,
          summary: '$key done',
          data: {'filePath': key},
        ),
      ),
    );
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
  Future<ChatTurn?> getTurn(int id) async => turns[id];

  @override
  Future<void> markAwaitingToolConfirmation(int turnId) async {
    final turn = turns[turnId]!;
    turns[turnId] =
        turn.copyWith(status: ChatTurnStatus.awaitingToolConfirmation);
  }

  @override
  Future<void> markAwaitingUserInteraction(int turnId) async {
    final turn = turns[turnId]!;
    turns[turnId] =
        turn.copyWith(status: ChatTurnStatus.awaitingUserInteraction);
  }

  @override
  Future<void> markRunning(int turnId) async {
    final turn = turns[turnId]!;
    turns[turnId] = turn.copyWith(status: ChatTurnStatus.running);
  }

  @override
  Future<void> incrementIterationAndToolCount(int turnId) async {
    final turn = turns[turnId]!;
    turns[turnId] = turn.copyWith(
      iterationCount: turn.iterationCount + 1,
      toolCallCount: turn.toolCallCount + 1,
    );
  }

  @override
  Future<void> incrementToolCallCount(int turnId, {int by = 1}) async {
    final turn = turns[turnId]!;
    turns[turnId] = turn.copyWith(toolCallCount: turn.toolCallCount + by);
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
    );
  }

  @override
  Future<void> markFailed(int turnId, {String? errorMessage}) async {
    final turn = turns[turnId]!;
    turns[turnId] = turn.copyWith(
      status: ChatTurnStatus.failed,
      errorMessage: errorMessage,
    );
  }

  @override
  Future<void> incrementIteration(int turnId) async {
    final turn = turns[turnId]!;
    turns[turnId] = turn.copyWith(iterationCount: turn.iterationCount + 1);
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
    final result = steps.values.where((step) => step.turnId == turnId).toList();
    result.sort((left, right) => left.stepIndex.compareTo(right.stepIndex));
    return result;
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
    steps[stepId] = step.copyWith(status: ChatTurnStepStatus.running);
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
      completedAt: DateTime.now(),
    );
  }
}

class _InMemoryChatEventRepository extends ChatEventRepository {
  final List<ChatEvent> events = [];
  int reads = 0;
  void Function()? onRead;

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
    return _append(turnId, groupId, ChatEventType.userMessage, content);
  }

  @override
  Future<ChatEvent> appendToolResult({
    required int turnId,
    required int groupId,
    required String content,
    Map<String, dynamic>? payloadJson,
  }) async {
    return _append(
      turnId,
      groupId,
      ChatEventType.toolResult,
      content,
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
      turnId,
      groupId,
      ChatEventType.assistantToolCall,
      summary,
      payloadJson: payloadJson,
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
      turnId,
      groupId,
      ChatEventType.assistantToolConfirmation,
      summary,
      payloadJson: payloadJson,
    );
  }

  @override
  Future<ChatEvent> appendToolExecutionStarted({
    required int turnId,
    required int groupId,
    required String content,
    Map<String, dynamic>? payloadJson,
  }) async {
    return _append(
      turnId,
      groupId,
      ChatEventType.toolExecutionStarted,
      content,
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
      turnId,
      groupId,
      ChatEventType.assistantQuestionPrompt,
      content,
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
      turnId,
      groupId,
      ChatEventType.userInteractionResult,
      content,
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
      turnId,
      groupId,
      ChatEventType.toolError,
      content,
      payloadJson: payloadJson,
      status: errorCode,
    );
  }

  @override
  Future<ChatEvent> appendAssistantTextDelta({
    required int turnId,
    required int groupId,
    required String content,
  }) async {
    return _append(turnId, groupId, ChatEventType.assistantTextDelta, content);
  }

  @override
  Future<ChatEvent> appendAssistantPlannerMessage({
    required int turnId,
    required int groupId,
    required String content,
    Map<String, dynamic>? payloadJson,
  }) async {
    return _append(
      turnId,
      groupId,
      ChatEventType.assistantPlannerMessage,
      content,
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
      turnId,
      groupId,
      ChatEventType.assistantTextFinal,
      content,
      payloadJson: payloadJson,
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
      turnId,
      groupId,
      ChatEventType.finalAnswer,
      content,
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
    return _append(turnId, groupId, ChatEventType.turnStatus, content,
        payloadJson: continuedFromMessageId == null
            ? null
            : {'continuedFromMessageId': continuedFromMessageId});
  }

  @override
  Future<List<ChatEvent>> listEventsByTurn(int turnId) async {
    reads++;
    onRead?.call();
    return events.where((event) => event.turnId == turnId).toList();
  }

  Future<ChatEvent> _append(
    int turnId,
    int groupId,
    ChatEventType eventType,
    String? content, {
    Map<String, dynamic>? payloadJson,
    String? status,
  }) async {
    final event = ChatEvent(
      id: events.length + 1,
      turnId: turnId,
      groupId: groupId,
      sequence: events.where((event) => event.turnId == turnId).length + 1,
      eventType: eventType,
      role: MessageRole.system,
      content: content,
      payloadJson: payloadJson,
      status: status,
    );
    events.add(event);
    return event;
  }
}

class _NoopChatStorage implements ChatStorage {
  @override
  Future<void> updateGroupWorkspaceId(int groupId, String? workspaceId) async {}

  @override
  noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
