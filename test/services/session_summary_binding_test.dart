import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/llm/base_llm.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/session/context_compaction_config.dart';
import 'package:ai_chat/models/session/model_budget_profile.dart';
import 'package:ai_chat/models/session/session_runtime_config.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/repositories/session_context_snapshot_repository.dart';
import 'package:ai_chat/repositories/session_runtime_config_repository.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/model_budget_registry.dart';
import 'package:ai_chat/services/session_context_projector.dart';
import 'package:ai_chat/services/session_context_service.dart';
import 'package:ai_chat/services/session_llm_config_resolver.dart';
import 'package:ai_chat/services/session_summary_service.dart';
import 'package:ai_chat/services/session_token_budget_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  late DatabaseHelper storage;
  late ChatTurnRepository turns;
  late ChatEventRepository events;
  late SessionRuntimeConfigRepository runtimes;
  late SessionContextService service;
  late _SummaryModel model;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    storage = DatabaseHelper(
      databaseName:
          'summary-binding-${DateTime.now().microsecondsSinceEpoch}.db',
    );
    final db = await storage.database;
    addTearDown(() async {
      await db.close();
      await databaseFactory.deleteDatabase(db.path);
    });
    turns = ChatTurnRepository(storage);
    events = ChatEventRepository(storage);
    runtimes = SessionRuntimeConfigRepository(storage);
    model = _SummaryModel();
    final chat = ChatService(llm: model);
    service = SessionContextService(
      chatTurnRepository: turns,
      chatEventRepository: events,
      snapshotRepository: SessionContextSnapshotRepository(storage),
      chatStorage: storage,
      contextProjector: SessionContextProjector(),
      tokenBudgetService: SessionTokenBudgetService(
        modelBudgetRegistry: ModelBudgetRegistry(
          fallbackProfile: const ModelBudgetProfile(
            modelId: 'test',
            maxContextTokens: 10000,
            reservedOutputTokens: 500,
            reasoningReserveTokens: 0,
            safetyMarginTokens: 0,
            compactionConfig: ContextCompactionConfig(
              defaultRecentCompletedTurns: 2,
              recentTurnsMaxRatio: 1,
              autoCompactBufferTokens: 2000,
            ),
          ),
        ),
      ),
      summaryService: SessionSummaryService(chatService: chat),
      chatService: chat,
      runtimeConfigRepository: runtimes,
      runtimeConfigResolver: _Resolver(),
    );
  });

  Future<int> group(String name, {String? side}) async {
    final id = await storage.insertGroup(ChatGroup(title: name));
    await runtimes.upsert(SessionRuntimeConfig(
      groupId: id,
      providerId: 'provider',
      modelId: name,
      providerStyle: ChatTurnProviderStyle.openaiChatCompletions,
      sideModelId: side,
    ));
    return id;
  }

  Future<int> add(int groupId, String text, {bool running = false}) async {
    final id = await turns.createTurn(ChatTurn(
      groupId: groupId,
      status: running ? ChatTurnStatus.running : ChatTurnStatus.completed,
      userInput: text,
    ));
    await events.appendUserMessage(turnId: id, groupId: groupId, content: text);
    return id;
  }

  Future<PlannerIteration> plan(
      int groupId, String text, ChatConfig config) async {
    final current = await add(groupId, text, running: true);
    return service.preparePlannerIteration(
      groupId: groupId,
      currentTurnId: current,
      currentTurnTranscript: await events.listEventsByTurn(current),
      config: config,
    );
  }

  test(
      'parallel history and active compaction each use their execution binding',
      () async {
    final history = await group('travel', side: 'changed-after-send');
    final active = await group('music', side: 'other-choice');
    final first = ChatConfig(
      systemPrompt: '',
      runtimeConfigOverride: _config('travel'),
      sideRuntimeConfigOverride: _config('travel-summary'),
    );
    final second = ChatConfig(
      systemPrompt: '',
      runtimeConfigOverride: _config('music'),
      sideRuntimeConfigOverride: _config('music-summary'),
    );
    await add(history, 'itinerary ' * 3200);
    await add(history, 'keep');
    final results = await Future.wait([
      plan(history, 'continue', first),
      plan(active, 'concert ' * 5000, second),
    ]);
    expect(results.first.compaction, isNull);
    expect(results.last.compaction, isNotNull);
    expect(model.requests, hasLength(2));
    final one = model.requests.singleWhere((r) => r.config == first);
    final two = model.requests.singleWhere((r) => r.config == second);
    expect(one.input, startsWith('itinerary'));
    expect(two.input, startsWith('concert'));
    expect(model.defaultCalls, 0);
  });

  test('manual compaction uses the saved side slot, including primary fallback',
      () async {
    final one = await group('main', side: 'saved-side');
    final two = await group('standalone');
    for (final id in [one, two]) {
      await add(id, 'notes for $id');
      await add(id, 'keep');
      final result = await service.compactCompletedHistoryForGroup(groupId: id);
      expect(result.didCompactHistory, isTrue);
    }
    expect(model.requests.map((r) => r.config.sideRuntimeConfigOverride?.model),
        ['saved-side', 'standalone']);
    expect(model.defaultCalls, 0);
  });

  test('no-op or invalid saved bindings never send history to a global model',
      () async {
    final id = await group('main', side: 'deleted');
    await add(id, 'private notes');
    final empty = await service.compactCompletedHistoryForGroup(groupId: id);
    expect(empty.didCompactHistory, isFalse);
    await add(id, 'keep');
    final invalid = await service.compactCompletedHistoryForGroup(groupId: id);
    expect(invalid.didCompactHistory, isFalse);
    expect(invalid.snapshot, isNull);
    expect(model.requests, isEmpty);
    expect(model.defaultCalls, 0);
  });

  test('an injected generator takes precedence over a configurable model',
      () async {
    final summary = await SessionSummaryService(
      chatService: ChatService(llm: model),
      summaryGenerator: (_) async => '<summary>injected</summary>',
    ).summarize(
      groupId: 42,
      projectedHistory: const [],
      config: ChatConfig(
          systemPrompt: '', sideRuntimeConfigOverride: _config('side')),
    );
    expect(summary.summaryText, 'injected');
    expect(model.requests, isEmpty);
    expect(model.defaultCalls, 0);
  });
}

LLMConfig _config(String model) =>
    LLMConfig(apiKey: '', apiUrl: 'https://example.invalid', model: model);

class _Resolver implements SessionLlmConfigResolver {
  @override
  Future<LLMConfig?> resolveSideIfAvailable(
      SessionRuntimeConfig runtimeConfig) async {
    if (runtimeConfig.modelIdForSlot(SessionRuntimeSlot.side) == 'deleted') {
      return null;
    }
    return resolve(runtimeConfig, slot: SessionRuntimeSlot.side);
  }

  @override
  Future<LLMConfig> resolve(SessionRuntimeConfig runtimeConfig,
      {SessionRuntimeSlot slot = SessionRuntimeSlot.primary}) async {
    final model = runtimeConfig.modelIdForSlot(slot);
    if (model == 'deleted') throw StateError('model_not_found');
    return _config(model);
  }
}

class _SummaryModel extends BaseLLM implements RuntimeConfigurableBaseLlm {
  final requests = <({ChatConfig config, String input})>[];
  int defaultCalls = 0;

  @override
  Map<String, dynamic> get config => const {};

  @override
  String getModelName(ChatConfig config) => 'test';

  @override
  Future<String> summarizeConversation(List<ChatMessage> messages) async {
    defaultCalls++;
    return 'global';
  }

  @override
  Future<String> summarizeConversationWithConfig(List<ChatMessage> messages,
      {required ChatConfig config}) async {
    requests.add((config: config, input: messages.last.text));
    return '<summary>digest</summary>';
  }

  @override
  Future<String> processWebpageContentWithConfig({
    required String webpageContent,
    required String prompt,
    required ChatConfig config,
  }) =>
      throw UnimplementedError();
}
