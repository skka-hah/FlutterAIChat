import 'dart:async';
import 'dart:collection';

import 'package:ai_chat/models/agent/agent_loop_limits.dart';
import 'package:ai_chat/models/agent/model_tool_call.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/chat/send_message_request.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/tool/tool_definition.dart';
import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/repositories/session_context_snapshot_repository.dart';
import 'package:ai_chat/services/agent_planner_service.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/follow_up_dispatch_queue.dart';
import 'package:ai_chat/services/session_context_projector.dart';
import 'package:ai_chat/services/session_context_service.dart';
import 'package:ai_chat/services/session_summary_service.dart';
import 'package:ai_chat/services/turn_harness.dart';
import 'package:ai_chat/services/turn_verifier.dart';
import 'package:ai_chat/services/tool_call_service.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/services/transcript_builder_service.dart';
import 'package:flutter_test/flutter_test.dart';


import 'turn_harness_test_support.dart';

void main() {
  group('TurnHarness', () {
    group('partial decisions', () {
      late InMemoryChatEventRepository events;
      late InMemoryChatTurnRepository turns;
      late InMemoryChatTurnStepRepository steps;
      late ChatTurn turn;
      final config = ChatConfig(systemPrompt: '');

      setUp(() async {
        events = InMemoryChatEventRepository();
        turns = InMemoryChatTurnRepository();
        steps = InMemoryChatTurnStepRepository();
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
            plannerService: NativeDecisionPlannerService([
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
            toolCallService: SequencedToolCallService(results),
            chatStorage: NoopChatStorage(),
          );

      const written = ToolPreparationResult(
        toolResult: ToolResult(
          toolName: 'Write',
          status: ToolExecutionStatus.success,
          data: {'filePath': '/workspaces/.default/plan.md'},
        ),
      );


      group('filtered provider calls', () {
        late QueuedNativeDecisionLLM llm;
        late Map<String, dynamic> snapshot;
        late FollowUpDispatchQueue followUps;
        Future<TurnHarness> setupPlanner(
          List<(String?, String)> calls,
          List<ToolPreparationResult> results, {
          String? preamble,
          AgentLoopLimits limits = const AgentLoopLimits(),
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
          llm = QueuedNativeDecisionLLM([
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
          final storage = NoopChatStorage();
          return TurnHarness(
            plannerService: AgentPlannerService(
              llm: llm,
              toolPolicyService: await createToolPolicyService(),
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
            toolCallService: SequencedToolCallService(results),
            limits: limits,
            followUpDispatchQueue: followUps,
            chatStorage: storage,
            sessionContextService: SessionContextService(
              chatTurnRepository: turns,
              chatEventRepository: events,
              snapshotRepository: SessionContextSnapshotRepository(storage),
              chatStorage: storage,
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

  });
}
