import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:ai_chat/models/agent/agent_action.dart';
import 'package:ai_chat/models/agent/agent_loop_limits.dart';
import 'package:ai_chat/models/agent/model_tool_call.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/chat/send_message_request.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/repositories/session_context_snapshot_repository.dart';
import 'package:ai_chat/services/agent_planner_service.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/follow_up_dispatch_queue.dart';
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


import 'turn_harness_test_support.dart';

void main() {
  group('TurnHarness', () {
    test(
        'stops turn with max_iterations_reached when stop verifier keeps rejecting',
        () async {
      final eventRepository = InMemoryChatEventRepository();
      final turnRepository = InMemoryChatTurnRepository();
      final turn = ChatTurn(
        id: 5,
        groupId: 1,
        status: ChatTurnStatus.running,
        userInput: '继续完善这个回答直到确认完成',
      );
      await turnRepository.createTurn(turn);

      final harness = TurnHarness(
        plannerService: FakePlannerService([
          const AgentAction.respond('第一次回答'),
          const AgentAction.respond('第二次回答'),
        ]),
        turnRepository: turnRepository,
        eventRepository: eventRepository,
        transcriptBuilderService: TranscriptBuilderService(
          eventRepository: eventRepository,
        ),
        turnVerifier: NeverStopVerifier(),
        toolCallService: FakeToolCallService(
          executeResult: const ToolPreparationResult.noTool(),
        ),
        limits: const AgentLoopLimits(maxIterations: 1),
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
      final eventRepository = InMemoryChatEventRepository();
      final turnRepository = InMemoryChatTurnRepository();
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
        plannerService: NativeDecisionPlannerService([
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
        turnVerifier: AlwaysStopVerifier(),
        toolCallService: FakeToolCallService(
          executeResult: const ToolPreparationResult.noTool(),
        ),
        limits: const AgentLoopLimits(),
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
      expect(emitted.last.content, '继续基于当前上下文给出结果');
      expect(
          (await turnRepository.getTurn(50))!.status, ChatTurnStatus.completed);
    });

    test('stops turn with max_tool_calls_reached before planner continues',
        () async {
      final eventRepository = InMemoryChatEventRepository();
      final turnRepository = InMemoryChatTurnRepository();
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
        limits: const AgentLoopLimits(maxToolCallsPerTurn: 3),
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
      final eventRepository = InMemoryChatEventRepository();
      final turnRepository = InMemoryChatTurnRepository();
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
        limits: const AgentLoopLimits(maxDuration: Duration(minutes: 1)),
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
      final events = InMemoryChatEventRepository();
      final turns = InMemoryChatTurnRepository();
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
      final llm = QueuedNativeDecisionLLM(const [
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
        turnVerifier: AlwaysStopVerifier(),
        toolCallService: FakeToolCallService(
          executeResult: const ToolPreparationResult.noTool(),
        ),
        limits: const AgentLoopLimits(
          maxActiveDuration: Duration(milliseconds: 180),
        ),
        chatStorage: NoopChatStorage(),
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
        late QueuedNativeDecisionLLM llm;
        late FollowUpDispatchQueue followUps;
        late List<(String, String)> executed;

        setUp(() {
          llm = QueuedNativeDecisionLLM([]);
          followUps = FollowUpDispatchQueue();
          executed = [];
        });

        Future<TurnHarness> harness({SessionContextService? context}) async {
          final registry = ToolRuntimeRegistry(
            handlers: [
              for (final name in names)
                FixtureToolHandler(name, (context) {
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
          final storage = NoopChatStorage();
          final policy = await createToolPolicyService();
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

            final current = await harness(context: CompactAfterLookup());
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
        final storage = NoopChatStorage();
        late QueuedNativeDecisionLLM llm;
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
          llm = QueuedNativeDecisionLLM([]);
          policy = await createToolPolicyService();
          executed = [];
          followUps = FollowUpDispatchQueue();
          tools = ToolCallService(
            toolPolicyService: policy,
            toolExecutor: ToolExecutor(
              chatStorage: storage,
              webSearcher: ({
                required query,
                maxResults,
                includeImages = false,
                options,
              }) async {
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
                    tokenBudgetService: testTokenBudgetService(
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
          await harness(context: CompactAfterLookup())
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

    });
  });
}
