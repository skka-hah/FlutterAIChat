import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/llm/base_llm.dart';
import 'package:ai_chat/models/session/context_compaction_config.dart';
import 'package:ai_chat/models/session/model_budget_profile.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/repositories/session_context_snapshot_repository.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/model_budget_registry.dart';
import 'package:ai_chat/services/session_context_projector.dart';
import 'package:ai_chat/services/session_context_service.dart';
import 'package:ai_chat/services/session_summary_service.dart';
import 'package:ai_chat/services/session_token_budget_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  late int group;
  late ChatTurnRepository turns;
  late ChatEventRepository events;
  late SessionContextService service;
  late List<List<ChatMessage>> summaries;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    final storage = DatabaseHelper(
      databaseName:
          'summary-delivery-${DateTime.now().microsecondsSinceEpoch}.db',
    );
    final db = await storage.database;
    addTearDown(() async {
      await db.close();
      await databaseFactory.deleteDatabase(db.path);
    });
    group = await storage.insertGroup(ChatGroup(title: 'Delivery'));
    turns = ChatTurnRepository(storage);
    events = ChatEventRepository(storage);
    summaries = [];
    service = SessionContextService(
      chatTurnRepository: turns,
      chatEventRepository: events,
      snapshotRepository: SessionContextSnapshotRepository(storage),
      chatStorage: storage,
      contextProjector: SessionContextProjector(),
      tokenBudgetService: SessionTokenBudgetService(
        modelBudgetRegistry: ModelBudgetRegistry(
          fallbackProfile: const ModelBudgetProfile(
            modelId: 'summary-test',
            maxContextTokens: 10000,
            reservedOutputTokens: 500,
            reasoningReserveTokens: 0,
            safetyMarginTokens: 0,
            compactionConfig: ContextCompactionConfig(
              defaultRecentCompletedTurns: 2,
              autoCompactBufferTokens: 2000,
            ),
          ),
        ),
      ),
      summaryService: SessionSummaryService(summaryGenerator: (messages) async {
        summaries.add(messages);
        return '<summary>digest</summary>';
      }),
      chatService: ChatService(llm: _Model()),
    );
  });

  Future<int> start(String prompt) async {
    final id = await turns.createTurn(ChatTurn(
      groupId: group,
      status: ChatTurnStatus.running,
      userInput: prompt,
    ));
    if (prompt.isNotEmpty) {
      await events.appendUserMessage(
          turnId: id, groupId: group, content: prompt);
    }
    return id;
  }

  Future<int> deliver(String prompt, String answer) async {
    final id = await start(prompt);
    await events.appendAssistantTurnSnapshot(
      turnId: id,
      groupId: group,
      apiStyle: ChatTurnProviderStyle.openaiChatCompletions,
      rawAssistantMessageJson: {'role': 'assistant', 'content': answer},
    );
    await events.appendFinalAnswer(turnId: id, groupId: group, content: answer);
    await turns.markCompleted(id, finalResponseText: answer);
    return id;
  }

  Future<PlannerIteration> prepare(int id) async =>
      service.preparePlannerIteration(
        groupId: group,
        currentTurnId: id,
        currentTurnTranscript: await events.listEventsByTurn(id),
        config: ChatConfig(systemPrompt: ''),
      );

  test(
      'history summary attributes delivered answers and excludes failed, empty and retained answers',
      () async {
    await deliver('Route length?', 'Six kilometers.');
    final failed = await start('Lookup');
    await events.appendFinalAnswer(
        turnId: failed, groupId: group, content: 'Network failure');
    await turns.markFailed(failed);
    final output = await start('Create image');
    await events.appendAssistantPlannerMessage(
        turnId: output, groupId: group, content: 'In progress');
    await events.appendFinalAnswer(
        turnId: output,
        groupId: group,
        content: '',
        payloadJson: const {'deliveryOnly': true});
    await turns.markCompleted(output);
    await deliver('Next question', 'Retained answer');

    final result = await service.compactCompletedHistoryForGroup(
        groupId: group, keepRecentCompletedTurns: 1);
    expect(result.snapshot!.coveredUntilTurnId, output);
    final history = summaries.single.skip(1).toList();
    expect(history.map((m) => m.text), [
      'Route length?',
      allOf(contains('assistant'), contains('Six kilometers.')),
      'Create image',
    ]);
    expect(history[1].role, MessageRole.assistant);
  });

  test(
      'active compaction includes previous delivery once and excludes the in-flight response',
      () async {
    await deliver('When does it open?', 'At nine.');
    final current = await start('x' * 11000);
    await events.appendAssistantPlannerMessage(
        turnId: current, groupId: group, content: 'draft');
    final result = await prepare(current);
    expect(result.compaction!.coveredUntilTurnId, current);
    final history = summaries.single.skip(1).toList();
    expect(history.map((m) => m.text),
        ['When does it open?', contains('At nine.'), startsWith('xxxx')]);
    expect(history[1].role, MessageRole.assistant);
  });

  test(
      'regular replay uses raw snapshots only and ignores a UI-only final event for window selection',
      () async {
    await deliver('Earlier', 'First result');
    final orphan = await start('');
    await events.appendFinalAnswer(
        turnId: orphan, groupId: group, content: 'UI only');
    await turns.markCompleted(orphan);
    await deliver('Later', 'Second result');
    final result = await prepare(await start('Continue'));
    expect(summaries, isEmpty);
    expect(
        result.carriers
            .whereType<RawAssistantCarrier>()
            .map((c) => c.rawJson['content']),
        ['First result', 'Second result']);
    final text = result.carriers
        .whereType<SyntheticCarrier>()
        .map((c) => c.content)
        .join();
    expect(text, isNot(contains('result')));
    expect(text, isNot(contains('UI only')));
  });
}

class _Model extends Fake implements BaseLLM {
  @override
  String getModelName(ChatConfig config) => 'summary-test';
}
