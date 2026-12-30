import 'dart:io';

import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/llm/base_llm.dart';
import 'package:ai_chat/models/session/context_compaction_config.dart';
import 'package:ai_chat/models/session/model_budget_profile.dart';
import 'package:ai_chat/models/session/session_context_snapshot.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/repositories/session_context_snapshot_repository.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_budget_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_discovery_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_host_adapters.dart';
import 'package:ai_chat/services/file_tools/file_tool_path_policy.dart';
import 'package:ai_chat/services/file_tools/file_tool_read_formatter.dart';
import 'package:ai_chat/services/file_tools/file_tool_root_service.dart';
import 'package:ai_chat/services/file_tools/file_tool_session_guard.dart';
import 'package:ai_chat/services/file_tools/file_tool_write_service.dart';
import 'package:ai_chat/services/memory/memory_session.dart';
import 'package:ai_chat/services/memory/memory_store.dart';
import 'package:ai_chat/services/model_budget_registry.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/services/prompt/runtime_user_context_service.dart';
import 'package:ai_chat/services/session_context_projector.dart';
import 'package:ai_chat/services/session_context_service.dart';
import 'package:ai_chat/services/session_summary_service.dart';
import 'package:ai_chat/services/session_token_budget_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  late int groupId;
  late _CountingTurns turns;
  late _CountingEvents events;
  late SessionContextSnapshotRepository snapshots;
  late SessionContextService service;
  late List<List<String>> summaries;
  Future<void> Function()? duringSummary;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late DatabaseHelper storage;
  SessionContextService withWindow(
    DatabaseHelper storage,
    ContextCompactionConfig policy, {
    RuntimeNowProvider? clock,
  }) {
    return SessionContextService(
      chatTurnRepository: turns,
      chatEventRepository: events,
      snapshotRepository: snapshots,
      chatStorage: storage,
      contextProjector: SessionContextProjector(),
      tokenBudgetService: SessionTokenBudgetService(
        modelBudgetRegistry: ModelBudgetRegistry(
          fallbackProfile: ModelBudgetProfile(
            modelId: 'iteration-test',
            maxContextTokens: 10000,
            reservedOutputTokens: 500,
            reasoningReserveTokens: 0,
            safetyMarginTokens: 0,
            compactionConfig: policy,
          ),
        ),
      ),
      summaryService: SessionSummaryService(
        summaryGenerator: (messages) async {
          summaries.add(messages.map((m) => m.text).toList());
          await duringSummary?.call();
          return '<summary>updated digest</summary>';
        },
      ),
      chatService: ChatService(llm: _Model()),
      runtimeUserContextService: RuntimeUserContextService(nowProvider: clock),
    );
  }

  setUp(() async {
    storage = DatabaseHelper(
      databaseName:
          'planner-iteration-${DateTime.now().microsecondsSinceEpoch}.db',
    );
    final db = await storage.database;
    addTearDown(() async {
      await db.close();
      await databaseFactory.deleteDatabase(db.path);
    });
    groupId = await storage.insertGroup(ChatGroup(title: 'History'));
    turns = _CountingTurns(storage);
    events = _CountingEvents(storage);
    snapshots = SessionContextSnapshotRepository(storage);
    summaries = [];
    duringSummary = null;
    service = withWindow(
        storage,
        const ContextCompactionConfig(
          defaultRecentCompletedTurns: 2,
          recentTurnsMaxRatio: 1,
          autoCompactBufferTokens: 2000,
        ));
  });

  Future<int> add(String text,
      {ChatTurnStatus status = ChatTurnStatus.completed}) async {
    final id = await turns.createTurn(ChatTurn(
      groupId: groupId,
      status: status,
      userInput: text,
    ));
    if (text.isNotEmpty) {
      await events.appendUserMessage(
          turnId: id, groupId: groupId, content: text);
    }
    return id;
  }

  Future<PlannerIteration> prepare(
    int current, {
    MemorySession? memory,
    AgentRun? run,
  }) async {
    return service.preparePlannerIteration(
      groupId: groupId,
      currentTurnId: current,
      currentTurnTranscript: await events.listEventsByTurn(current),
      config: ChatConfig(systemPrompt: '', memory: memory, run: run),
    );
  }

  List<String> texts(PlannerIteration result) => result.carriers
      .whereType<SyntheticCarrier>()
      .map((c) => c.content)
      .toList();

  test('retains clock prefixes across sequential tool batches and next turn',
      () async {
    var now = DateTime.utc(2027, 1, 1, 23, 59, 59);
    service = withWindow(
      storage,
      const ContextCompactionConfig(
        defaultRecentCompletedTurns: 2,
        recentTurnsMaxRatio: 1,
        autoCompactBufferTokens: 2000,
      ),
      clock: () => now,
    );
    final runManager = AgentRunManager();
    final firstTurnId =
        await add('Read the receipt', status: ChatTurnStatus.running);
    const raw = {
      'role': 'assistant',
      'tool_calls': [
        {
          'id': 'receipt_call',
          'type': 'function',
          'function': {'name': 'Read', 'arguments': '{"path":"receipt"}'},
        },
      ],
    };
    late List<String> initialPrefix;
    late List<String> toolPrefix;
    final firstRun = runManager.start(
        groupId: groupId,
        execute: (run) async {
          run.bindTurn(firstTurnId);
          final initial = await prepare(firstTurnId, run: run);
          initial.onRequestDispatched!();
          initialPrefix = texts(initial);
          expect(initialPrefix[initialPrefix.length - 2], 'Read the receipt');
          expect(initialPrefix.last, contains('# planningClockSample'));
          expect(initialPrefix.last, contains('2027-01-01T23:59:59+00:00'));

          await events.appendAssistantTurnSnapshot(
            groupId: groupId,
            turnId: firstTurnId,
            apiStyle: ChatTurnProviderStyle.openaiChatCompletions,
            rawAssistantMessageJson: raw,
          );
          await events.appendToolResult(
            turnId: firstTurnId,
            groupId: groupId,
            content: 'Receipt contents',
            payloadJson: const {
              'providerCallId': 'receipt_call',
              'toolName': 'Read'
            },
          );
          now = DateTime.utc(2027, 1, 2, 0, 0, 1);
          final next = await prepare(firstTurnId, run: run);
          next.onRequestDispatched!();
          toolPrefix = texts(next);
          final continuation = next.carriers;
          expect(
              continuation.take(initialPrefix.length).map(
                    (carrier) => (carrier as SyntheticCarrier).content,
                  ),
              initialPrefix);
          final suffix = continuation.skip(initialPrefix.length).toList();
          expect((suffix[0] as RawAssistantCarrier).rawJson, raw);
          expect((suffix[1] as SyntheticCarrier).toolCallId, 'receipt_call');
          expect((suffix.last as SyntheticCarrier).content,
              contains('2027-01-02T00:00:01+00:00'));

          final tools = {'stock_call': 'Grep', 'path_call': 'Glob'};
          await events.appendAssistantTurnSnapshot(
            groupId: groupId,
            turnId: firstTurnId,
            apiStyle: ChatTurnProviderStyle.openaiChatCompletions,
            rawAssistantMessageJson: {
              'role': 'assistant',
              'tool_calls': [
                for (final entry in tools.entries)
                  {
                    'id': entry.key,
                    'type': 'function',
                    'function': {'name': entry.value, 'arguments': '{}'},
                  },
              ],
            },
          );
          for (final entry in tools.entries) {
            await events.appendToolResult(
              groupId: groupId,
              turnId: firstTurnId,
              content: '${entry.value} receipt',
              payloadJson: {
                'providerCallId': entry.key,
                'toolName': entry.value
              },
            );
          }
          now = DateTime.utc(2027, 1, 2, 0, 0, 2);
          final nextBatch = await prepare(firstTurnId, run: run);
          nextBatch.onRequestDispatched!();
          final afterBatch = nextBatch.carriers;
          final replayedPrefix = afterBatch.take(continuation.length);
          expect(
              replayedPrefix
                  .whereType<SyntheticCarrier>()
                  .map((c) => c.content),
              toolPrefix);
          final batchSuffix = afterBatch.skip(continuation.length).toList();
          expect(batchSuffix, hasLength(4));
          expect(batchSuffix.first, isA<RawAssistantCarrier>());
          expect((batchSuffix[1] as SyntheticCarrier).toolCallId, 'stock_call');
          expect((batchSuffix[2] as SyntheticCarrier).toolCallId, 'path_call');
          expect((batchSuffix.last as SyntheticCarrier).content,
              contains('2027-01-02T00:00:02+00:00'));
          await turns.markCompleted(firstTurnId,
              finalResponseText: 'Receipt read');
          return AgentRunOutcome.completed;
        });
    await firstRun!.done;

    final followUpId =
        await add('Which warehouse?', status: ChatTurnStatus.running);
    now = DateTime.utc(2027, 1, 2, 0, 0, 3);
    final followUpRun = runManager.start(
        groupId: groupId,
        execute: (run) async {
          run.bindTurn(followUpId);
          final followUp = await prepare(followUpId, run: run);
          expect(texts(followUp).take(toolPrefix.length), toolPrefix);
          expect(texts(followUp).last, contains('2027-01-02T00:00:03+00:00'));
          return AgentRunOutcome.completed;
        });
    await followUpRun!.done;
    final recorded = await events.listEventsByTurn(firstTurnId);
    expect(recorded.map((event) => event.content).join(),
        isNot(contains('planningClockSample')));
  });

  test(
      'repeat advice is temporary, follows the receipts and works outside search',
      () async {
    final id = await add('check status', status: ChatTurnStatus.running);
    for (var i = 1; i <= 3; i++) {
      final call = {'toolName': 'Read', 'providerCallId': 'r$i', 'stepId': i};
      await events.appendAssistantTurnSnapshot(
        groupId: groupId,
        turnId: id,
        apiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        rawAssistantMessageJson: {
          'role': 'assistant',
          'tool_calls': [
            {
              'id': 'r$i',
              'type': 'function',
              'function': {'name': 'Read', 'arguments': '{"path":"status"}'}
            }
          ]
        },
      );
      const args = {'path': 'status'};
      await events.appendToolCall(
          turnId: id,
          groupId: groupId,
          toolName: 'Read',
          arguments: args,
          summary: 'reading',
          payloadJson: {...call, 'arguments': args});
      await events.appendToolResult(
          turnId: id,
          groupId: groupId,
          content: 'read',
          payloadJson: {
            ...call,
            'status': 'success',
            'data': {'content': 'waiting'}
          });
      final messages = (await prepare(id)).carriers;
      final clock = messages.last as SyntheticCarrier;
      expect(clock.content, contains('# currentDate'));
      final last = messages[messages.length - 2] as SyntheticCarrier;
      if (i < 3) {
        expect(last.role, SyntheticRole.toolResult);
      } else {
        expect(last.role, SyntheticRole.user);
        expect(last.isRuntimeReminder, isTrue);
        expect(last.content, startsWith('<system-reminder>'));
        expect((messages[messages.length - 3] as SyntheticCarrier).toolCallId,
            'r3');
        expect((await events.listEventsByTurn(id)).last.eventType,
            ChatEventType.toolResult);
      }
    }
  });

  test('short answers can refer to the beginning without summary or lookup',
      () async {
    service = withWindow(
        storage, const ContextCompactionConfig(autoCompactBufferTokens: 2000));
    const first = 'Do not use a car.';
    const correction = 'A rental car is now fine.';
    await add(first);
    for (var i = 0; i < 9; ++i) {
      await add('Question $i');
    }
    await add(correction);
    final current = await add('Use our original constraints',
        status: ChatTurnStatus.running);
    final result = await prepare(current);
    expect(
        texts(result),
        containsAllInOrder(
            [first, 'Question 8', correction, 'Use our original constraints']));
    expect(result.historyReminder, isNull);
    expect(summaries, isEmpty);
    expect(turns.reads, 1);
  });

  test('long provider output cannot slip into the extended text window',
      () async {
    service = withWindow(
        storage, const ContextCompactionConfig(autoCompactBufferTokens: 2000));
    final earlier = await add('Brief request');
    await events.appendAssistantTurnSnapshot(
      turnId: earlier,
      groupId: groupId,
      apiStyle: ChatTurnProviderStyle.openaiResponses,
      rawAssistantMessageJson: {
        'output': [
          {
            'type': 'message',
            'role': 'assistant',
            'content': [
              {'type': 'output_text', 'text': 'long output ' * 2000},
            ],
          },
        ],
      },
    );
    for (var i = 0; i < 6; ++i) {
      await add('Chapter $i');
    }
    final current = await add('Continue', status: ChatTurnStatus.running);
    final result = await prepare(current);
    expect(texts(result), isNot(contains('Brief request')));
    expect(result.carriers.whereType<RawAssistantCarrier>(), isEmpty);
    expect(texts(result),
        containsAllInOrder(['Chapter 0', 'Chapter 5', 'Continue']));
    expect(result.historyReminder, isNotNull);
    expect(summaries, isEmpty);
  });

  test(
      'an oversized earlier turn stops expansion with a localized, scoped boundary',
      () async {
    service = withWindow(
        storage, const ContextCompactionConfig(autoCompactBufferTokens: 2000));
    await add('old document');
    await add('z' * 5000);
    final included = await add('the new format');
    for (var i = 0; i < 6; ++i) {
      await add('Section $i');
    }
    final current = await add('按开头的要求继续', status: ChatTurnStatus.running);
    final result = await service.preparePlannerIteration(
        groupId: groupId,
        currentTurnId: current,
        currentTurnTranscript: await events.listEventsByTurn(current),
        config:
            ChatConfig(systemPrompt: '', promptLocale: PromptLocale.chinese));
    expect(texts(result), isNot(contains('old document')));
    expect(texts(result), contains('the new format'));
    expect(result.historyReminder, contains('轮次 $included'));
    expect(texts(result).join(), isNot(contains('轮次 $included')));
    expect(summaries, isEmpty);
  });

  test('spare turns cannot start an otherwise unnecessary summary', () async {
    service = withWindow(
        storage, const ContextCompactionConfig(autoCompactBufferTokens: 2000));
    await add('x' * 3300);
    for (var i = 0; i < 6; ++i) {
      await add('note $i');
    }
    final current = await add('a' * 6950, status: ChatTurnStatus.running);
    final result = await prepare(current);
    expect(texts(result), contains('note 0'));
    expect(texts(result), isNot(contains('x' * 3300)));
    expect(summaries, isEmpty);
    expect(result.compaction, isNull);
  });

  test(
      'one history read per decision, including new tool evidence on the next step',
      () async {
    await add('outside window');
    final first = await add('first');
    await add('failed', status: ChatTurnStatus.failed);
    final second = await add('second');
    final current = await add('research', status: ChatTurnStatus.running);
    await add('later turn');

    final before = await prepare(current);
    expect(turns.reads, 1);
    expect(events.batches.single, {first, second});
    expect(before.historyReminder, contains('turn $first'));
    expect(texts(before), containsAllInOrder(['first', 'second', 'research']));
    expect(before.compaction, isNull);

    await events.appendAssistantTurnSnapshot(
      groupId: groupId,
      turnId: current,
      apiStyle: ChatTurnProviderStyle.openaiChatCompletions,
      rawAssistantMessageJson: const {
        'role': 'assistant',
        'tool_calls': [
          {
            'id': 'call_1',
            'type': 'function',
            'function': {
              'name': 'web_search',
              'arguments': '{"query":"museum"}'
            }
          },
        ],
      },
    );
    await events.appendToolResult(
      groupId: groupId,
      turnId: current,
      content: 'UI summary',
      payloadJson: const {
        'providerCallId': 'call_1',
        'toolName': 'web_search',
        'status': 'success',
        'data': {
          'results': [
            {'title': 'Museum', 'snippet': 'Open on Sundays'}
          ]
        },
      },
    );
    final after = await prepare(current);
    expect(turns.reads, 2);
    expect(events.batches, [
      {first, second},
      {first, second}
    ]);
    final previousReplayItems = before.carriers.length - 1;
    final appended = after.carriers.skip(previousReplayItems).toList();
    expect(appended, hasLength(4));
    expect(appended.first, isA<RawAssistantCarrier>());
    final tool = appended[1] as SyntheticCarrier;
    expect(tool.role, SyntheticRole.toolResult);
    expect(tool.toolCallId, 'call_1');
    expect(tool.content, contains('Open on Sundays'));
    expect(tool.content, isNot(contains('UI summary')));
    final hint = appended[2] as SyntheticCarrier;
    expect(hint.role, SyntheticRole.user);
    expect(hint.isRuntimeReminder, isTrue);
    expect(hint.content, startsWith('<system-reminder>'));
    expect(hint.content, isNot(contains('Open on Sundays')));
    expect(
        (appended.last as SyntheticCarrier).content, contains('# currentDate'));
    expect(summaries, isEmpty);

    // The temporary hint is budgeted for this decision only. The stored
    // transcript still replays the original call and result together.
    final transcript = await events.listEventsByTurn(current);
    final replay = SessionContextService.transcriptCarriers(transcript);
    expect(replay, hasLength(3));
    expect((replay.last as SyntheticCarrier).content, tool.content);
    final state = await service.buildPlannerContextState(
      groupId: groupId,
      currentTurnId: current,
      currentTurnTranscript: transcript,
      config: ChatConfig(systemPrompt: ''),
    );
    expect(state.currentTurnMessages.last.text, hint.content);
    expect(
        state.budgetEvaluation.currentTurnTokens,
        SessionTokenBudgetService()
            .estimateMessagesTokens(state.currentTurnMessages));
  });

  test(
      'empty and status-only turns trigger backfill until two useful turns are found',
      () async {
    await add('too old');
    final previous = await add('previous');
    final empty = await add('');
    final statusOnly = await add('');
    await events.appendTurnStatus(
        turnId: statusOnly, groupId: groupId, content: 'done');
    final last = await add('last');
    final current = await add('continue', status: ChatTurnStatus.running);

    final result = await prepare(current);
    expect(texts(result), containsAllInOrder(['previous', 'last', 'continue']));
    expect(events.batches.first, {statusOnly, last});
    expect(events.batches.expand((ids) => ids),
        unorderedEquals([previous, empty, statusOnly, last]));
    expect(turns.reads, 1);
    expect(summaries, isEmpty);
  });

  test(
      'compaction includes the entire uncovered prefix exactly once, then advances the snapshot',
      () async {
    final covered = await add('already covered');
    await snapshots.upsertLatest(SessionContextSnapshot(
      groupId: groupId,
      summaryText: 'earlier digest',
      coveredUntilTurnId: covered,
    ));
    final older = await add('older');
    await add('cancelled', status: ChatTurnStatus.cancelled);
    final middle = await add('middle');
    // 8k carrier tokens fit the recent-turn cap but trigger compaction.
    final longText = 'history ' * 4000;
    final boundary = await add(longText);
    final kept = await add('keep');
    final current = await add('current', status: ChatTurnStatus.running);

    final result = await prepare(current);
    expect(result.compaction, isNull);
    expect(turns.reads, 1);
    expect(events.batches.expand((ids) => ids),
        unorderedEquals([older, middle, boundary, kept]));
    expect(summaries.single.skip(1),
        ['earlier digest', 'older', 'middle', longText.trim()]);
    expect((await snapshots.getLatestByGroup(groupId))!.coveredUntilTurnId,
        boundary);
    expect(texts(result),
        containsAllInOrder([contains('updated digest'), 'keep', 'current']));
    expect(texts(result), isNot(contains('older')));

    events.batches.clear();
    final next = await prepare(current);
    expect(events.batches.single, {kept});
    expect(result.historyReminder, isNull);
    expect(next.historyReminder, isNull);
    expect(summaries, hasLength(1));
    expect(texts(next),
        containsAllInOrder([contains('updated digest'), 'keep', 'current']));
  });

  test(
      'a failed history summary inside the input budget is not retried as an active summary',
      () async {
    await add('outside the normal window ' * 1000);
    final history = 'history ' * 4000;
    await add(history);
    await add('keep');
    final current = await add('continue', status: ChatTurnStatus.running);
    duringSummary = () async => throw StateError('summary offline');

    final result = await prepare(current);
    expect(summaries, hasLength(1));
    expect(result.compaction, isNull);
    expect(texts(result),
        containsAllInOrder([history.trim(), 'keep', 'continue']));
    expect(texts(result).join(), isNot(contains('outside the normal window')));
    expect(await snapshots.getLatestByGroup(groupId), isNull);
    expect(turns.reads, 1);
  });

  test(
      'a required active summary after a failed history pass still covers the entire prefix',
      () async {
    await add('earlier constraint');
    final history = 'history ' * 4000;
    await add(history);
    await add('keep');
    final input = 'x' * 3000;
    final current = await add(input, status: ChatTurnStatus.running);
    duringSummary = () async {
      if (summaries.length == 1) throw StateError('history unavailable');
    };

    final result = await prepare(current);
    expect(summaries, hasLength(2));
    expect(summaries.last.skip(1),
        ['earlier constraint', history.trim(), 'keep', input]);
    expect(result.carriers, isEmpty);
    expect(result.compaction?.coveredUntilTurnId, current);
    expect(turns.reads, 1);
  });

  for (final change in ['pause', 'delete', 'unchanged']) {
    test('memory during history summarization: $change', () async {
      final store = await _memoryStore();
      const note = 'Use metric units for hiking distances';
      await store.save(
        name: 'Hiking',
        description: 'Route units',
        type: 'user',
        text: note,
      );
      final topic = (await store.list()).single;
      var enabled = true;
      var selections = 0;
      final memory = MemorySession(
        store: store,
        canRecall: () async => enabled,
        canSave: () async => false,
        decide: (_, __) async {
          selections++;
          return '{"ignore":false,"ids":[0]}';
        },
      );
      await add('history ' * 4000);
      await add('keep');
      final current = await add('Plan a hike', status: ChatTurnStatus.running);
      // Interleave a settings action between recall and the summary response.
      duringSummary = () async {
        if (change == 'pause') enabled = false;
        if (change == 'delete') await store.delete(topic);
      };

      final result = await prepare(current, memory: memory);
      expect(selections, 1);
      expect(summaries.single.join(), isNot(contains(note)));
      expect(result.compaction, isNull);
      expect(
          texts(result),
          containsAllInOrder(
              [contains('updated digest'), 'keep', 'Plan a hike']));
      expect(texts(result).join(),
          change == 'unchanged' ? contains(note) : isNot(contains(note)));
      expect(turns.reads, 1);
    });
  }

  test(
      'active-turn compaction prepares an exact boundary and preserves recovery when the continuation insert fails',
      () async {
    final current =
        await add('Summarize my notes', status: ChatTurnStatus.running);
    final event = await events.appendUserMessage(
      turnId: current,
      groupId: groupId,
      kind: ChatEventUserMessageKind.followUp,
      content: 'x' * 11000,
    );
    final result = await prepare(current);
    expect(turns.reads, 1);
    expect(events.batches, isEmpty);
    expect(result.carriers, isEmpty);
    final compaction = result.compaction!;
    expect(compaction.coveredUntilTurnId, current);
    expect(compaction.coveredUntilEventId, event.id);
    expect(compaction.didWriteBoundary, isFalse);
    expect(compaction.boundaryEvent, isNull);
    expect(await snapshots.getLatestByGroup(groupId), isNull);
    expect(summaries, hasLength(1));

    final database = await storage.database;
    await database.execute('''
      CREATE TEMP TRIGGER reject_continuation
      BEFORE INSERT ON chat_turns
      BEGIN SELECT RAISE(ABORT, 'continuation unavailable'); END
    ''');
    await expectLater(
      turns.createCompactionContinuation(
        current,
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: compaction.continuationUserInput,
        ),
      ),
      throwsA(isA<DatabaseException>()),
    );
    expect((await storage.getTurnsByGroup(groupId)).single.status,
        ChatTurnStatus.running);
    expect(await snapshots.getLatestByGroup(groupId), isNull);
    expect((await events.listEventsByTurn(current)).last.id, event.id);

    expect(await turns.interruptAbandonedTurns(), isEmpty);
    expect(
        (await turns.getTurn(current))?.stopReason, 'app_process_interrupted');
    final draft = await turns.continuationDraft(groupId, current);
    expect(draft?.text, contains('Summarize my notes'));
    expect(draft?.text, contains(event.content!));
  });
}

Future<MemoryStore> _memoryStore() async {
  final directory = await Directory.systemTemp.createTemp('planner-memory-');
  addTearDown(() => directory.delete(recursive: true));
  final root = FileToolRootService(rootDirectory: directory);
  final policy = FileToolPathPolicy(rootService: root);
  final guard = FileToolSessionGuard();
  return MemoryStore(FileToolHostAdapters(
    rootService: root,
    sessionGuard: guard,
    pathPolicy: policy,
    budgetService: const FileToolBudgetService(),
    readFormatter: const FileToolReadFormatter(),
    discoveryService:
        FileToolDiscoveryService(rootService: root, pathPolicy: policy),
    writeService: FileToolWriteService(rootService: root, sessionGuard: guard),
  ));
}

class _CountingTurns extends ChatTurnRepository {
  _CountingTurns(super.storage);

  int reads = 0;

  @override
  Future<List<ChatTurn>> getTurnsByGroup(int groupId) {
    reads++;
    return super.getTurnsByGroup(groupId);
  }
}

class _CountingEvents extends ChatEventRepository {
  _CountingEvents(super.storage);

  final batches = <Set<int>>[];

  @override
  Future<List<ChatEvent>> listEventsForTurns(int groupId, Set<int> turnIds) {
    batches.add(Set.of(turnIds));
    return super.listEventsForTurns(groupId, turnIds);
  }

  @override
  Future<List<ChatEvent>> listEventsByGroup(int groupId) =>
      throw StateError('Planner should not read every event in the group');
}

class _Model implements BaseLLM {
  @override
  String getModelName(ChatConfig config) => 'iteration-test';

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}
