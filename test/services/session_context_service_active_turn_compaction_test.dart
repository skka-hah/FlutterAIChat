import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/llm/base_llm.dart';
import 'package:ai_chat/models/session/context_compaction_config.dart';
import 'package:ai_chat/models/session/model_budget_profile.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/repositories/session_context_snapshot_repository.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/model_budget_registry.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/services/session_context_projector.dart';
import 'package:ai_chat/services/session_context_service.dart';
import 'package:ai_chat/services/session_summary_service.dart';
import 'package:ai_chat/services/session_token_budget_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('SessionContextService active-turn compaction', () {
    test(
        'detects active-turn compaction candidate when current transcript exceeds trigger',
        () async {
      final storage = DatabaseHelper(
        databaseName:
            'session_context_service_active_turn_compaction_plan_test.db',
      );
      final groupId = await storage.insertGroup(
        ChatGroup(
          title: 'Active Turn Compaction Plan',
        ),
      );
      final turnRepository = ChatTurnRepository(storage);
      final eventRepository = ChatEventRepository(storage);
      final snapshotRepository = SessionContextSnapshotRepository(storage);
      final currentTurnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: '继续当前任务',
        ),
      );

      final service = SessionContextService(
        chatTurnRepository: turnRepository,
        chatEventRepository: eventRepository,
        snapshotRepository: snapshotRepository,
        chatStorage: storage,
        contextProjector: SessionContextProjector(),
        tokenBudgetService: _testTokenBudgetService(
          maxContextTokens: 300,
          reservedOutputTokens: 50,
          safetyMarginTokens: 20,
        ),
        summaryService: SessionSummaryService(
          summaryGenerator: (_) async =>
              '<summary>Current Work: continue task</summary>',
        ),
        chatService: ChatService(llm: _FakeBaseLlm()),
      );

      final transcript = [
        ChatEvent(
          turnId: currentTurnId,
          groupId: groupId,
          sequence: 1,
          eventType: ChatEventType.userMessage,
          role: MessageRole.user,
          content: 'old user message before compaction',
        ),
        ChatEvent(
          turnId: currentTurnId,
          groupId: groupId,
          sequence: 2,
          eventType: ChatEventType.toolResult,
          role: MessageRole.assistant,
          content: '已执行联网搜索',
          payloadJson: const {
            'toolName': 'web_search',
            'status': 'success',
            'summary': '已执行联网搜索',
            'providerCallId': 'call_web_1',
            'data': {
              'query': 'Claude latest news 2026',
              'results': [
                {
                  'title': 'Claude latest update',
                  'url': 'https://example.com/claude-latest',
                  'snippet':
                      'a very long snippet used to push the current turn over the trigger threshold',
                },
              ],
            },
          },
        ),
      ];

      final plan = await service.planActiveTurnCompaction(
        groupId: groupId,
        currentTurnId: currentTurnId,
        currentTurnTranscript: transcript,
        config: ChatConfig(systemPrompt: '你是一个助手'),
        boundaryEventId: 2,
      );

      expect(plan, isNotNull);
      expect(plan!.coveredUntilTurnId, currentTurnId);
      expect(plan.coveredUntilEventId, 2);
      expect(plan.continuationSummaryText, contains('Current Work'));
      expect(plan.continuationSummaryText, contains('继续当前任务'));
      expect(plan.continuationSummaryText, contains('reference only'));

      await storage.deleteGroup(groupId);
    });

    for (final (locale, request, second, choice, latest) in [
      (PromptLocale.chinese, '准备活动方案', '安排在周五', '地点：会堂', '改成周六，地点不变'),
      (
        PromptLocale.english,
        'Prepare the memo',
        'Use HTML',
        'Audience: team',
        'Use Markdown instead'
      ),
    ]) {
      test(
          'compaction preserves accepted changes and decisions only (${locale.name})',
          () async {
        final storage = DatabaseHelper(
          databaseName: 'session_context_updates_${locale.name}.db',
        );
        final groupId = await storage.insertGroup(ChatGroup(title: 'Updates'));
        addTearDown(() => storage.deleteGroup(groupId));
        final turns = ChatTurnRepository(storage);
        final source = await turns.createTurn(ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: request,
        ));
        final service = SessionContextService(
          chatTurnRepository: turns,
          chatEventRepository: ChatEventRepository(storage),
          snapshotRepository: SessionContextSnapshotRepository(storage),
          chatStorage: storage,
          contextProjector: SessionContextProjector(),
          tokenBudgetService: _testTokenBudgetService(
            maxContextTokens: 2400,
            reservedOutputTokens: 100,
            safetyMarginTokens: 20,
          ),
          // The side model has missed the correction and the user's choice.
          summaryService: SessionSummaryService(
              summaryGenerator: (_) async => 'Task pending.'),
          chatService: ChatService(llm: _FakeBaseLlm()),
        );
        ChatEvent entry(int n, String text,
                {ChatEventType type = ChatEventType.userMessage,
                String? kind}) =>
            ChatEvent(
              groupId: groupId,
              turnId: source,
              sequence: n,
              eventType: type,
              content: text,
              payloadJson: {
                if (kind != null) 'userMessageKind': kind,
                if (type == ChatEventType.toolResult) ...{
                  'toolName': 'fetch_webpage',
                  'status': 'success',
                  'data': {'processedContent': text},
                },
                if (type == ChatEventType.userInteractionResult) ...{
                  'providerCallId': 'private_call_id',
                  'answersByQuestionId': {'q': choice},
                },
              },
            );
        final transcript = [
          entry(1, request, kind: 'start'),
          entry(2, second, kind: 'start'),
          entry(3, 'runtime-only', kind: 'systemReminder'),
          entry(4, 'not an answer',
              type: ChatEventType.assistantQuestionPrompt),
          entry(5, 'User answered AskUserQuestion:\n- $choice',
              type: ChatEventType.userInteractionResult),
          entry(6, 'internal data ' * 300, type: ChatEventType.toolResult),
          entry(7, latest, kind: 'followUp'),
          entry(8, 'after the boundary', kind: 'followUp'),
        ];
        final config = ChatConfig(systemPrompt: '', promptLocale: locale);
        final tooLong = await service.planActiveTurnCompaction(
          groupId: groupId,
          currentTurnId: source,
          currentTurnTranscript: [
            ...transcript.take(6),
            entry(7, '🌱' * 3000, kind: 'followUp'),
            entry(8, latest, kind: 'followUp'),
          ],
          config: config,
          boundaryEventId: 8,
        );
        expect(tooLong!.continuationSummaryText, contains(latest));
        expect(tooLong.continuationSummaryText, isNot(contains('🌱')));
        expect(tooLong.continuationSummaryText, isNot(contains(second)));
        final result = await service.applyActiveTurnCompaction(
          groupId: groupId,
          currentTurnId: source,
          currentTurnTranscript: transcript,
          config: config,
          boundaryEventId: 7,
        );
        final text = result!.snapshot.summaryText;
        expect(text, contains(request));
        expect(text, contains(second));
        expect(text, contains(choice));
        expect(text, contains(latest));
        expect(text.indexOf(latest), greaterThan(text.indexOf(choice)));
        expect(text.indexOf(choice), greaterThan(text.indexOf(second)));
        for (final skip in [
          'internal data',
          'runtime-only',
          'not an answer',
          'private_call_id',
          'after the boundary'
        ]) {
          expect(text, isNot(contains(skip)));
        }
        expect(request.allMatches(text), hasLength(1));
        await turns.markCompleted(source,
            stopReason: 'auto_compacted_continue');
        final next = await turns.createTurn(ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: request,
        ));
        final state = await service.buildPlannerContextState(
          groupId: groupId,
          currentTurnId: next,
          currentTurnTranscript: const [],
          config: config,
        );
        expect(state.budgetEvaluation.shouldCompact, isFalse);
        expect(state.currentTurnMessages.map((m) => m.text).join(),
            isNot(contains(latest)));
        expect(state.activeSnapshot!.summaryText, text);
        // Before the first provider reply in a continuation, a steer is also
        // a start. Restating the original request can reverse a later edit.
        final restored = await service.planActiveTurnCompaction(
          groupId: groupId,
          currentTurnId: next,
          currentTurnTranscript: [
            ChatEvent(
              groupId: groupId,
              turnId: next,
              sequence: 1,
              eventType: ChatEventType.userMessage,
              content: request,
              payloadJson: const {
                'userMessageKind': 'start',
                'dispatchMode': 'steer'
              },
            ),
            ChatEvent(
              groupId: groupId,
              turnId: next,
              sequence: 2,
              eventType: ChatEventType.toolResult,
              content: 'more data ' * 300,
            ),
          ],
          config: config,
          boundaryEventId: 2,
        );
        expect(restored!.continuationSummaryText, endsWith(request));
        await turns.markCompleted(next);
        final unrelated = await turns.createTurn(ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: 'Independent task',
        ));
        final fresh = await service.buildPlannerContextState(
          groupId: groupId,
          currentTurnId: unrelated,
          currentTurnTranscript: const [],
          config: config,
        );
        expect(fresh.continuationReminder, isNull);
        expect(fresh.currentTurnMessages, isEmpty);
      });
    }

    test('does not replay empty, oversized, or already summarized requests',
        () async {
      final storage = DatabaseHelper(
        databaseName: 'session_context_active_request_bounds_test.db',
      );
      final groupId = await storage.insertGroup(ChatGroup(title: 'Bounds'));
      final turns = ChatTurnRepository(storage);
      const summary = '已生成路线图。原始要求是从武汉出发，亲子自驾。';
      final service = SessionContextService(
        chatTurnRepository: turns,
        chatEventRepository: ChatEventRepository(storage),
        snapshotRepository: SessionContextSnapshotRepository(storage),
        chatStorage: storage,
        contextProjector: SessionContextProjector(),
        tokenBudgetService: _testTokenBudgetService(
          maxContextTokens: 300,
          reservedOutputTokens: 50,
          safetyMarginTokens: 20,
        ),
        summaryService:
            SessionSummaryService(summaryGenerator: (_) async => summary),
        chatService: ChatService(llm: _FakeBaseLlm()),
      );
      for (final input in ['  ', '超长消息' * 1000, ' 从武汉出发，亲子自驾 ']) {
        final turnId = await turns.createTurn(ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: input,
        ));
        final plan = await service.planActiveTurnCompaction(
          groupId: groupId,
          currentTurnId: turnId,
          currentTurnTranscript: [
            ChatEvent(
              turnId: turnId,
              groupId: groupId,
              sequence: 1,
              eventType: ChatEventType.toolResult,
              role: MessageRole.assistant,
              content: 'search result ' * 100,
            ),
          ],
          config: ChatConfig(systemPrompt: ''),
          boundaryEventId: 1,
        );
        expect(plan?.continuationSummaryText, summary);
      }

      final input = '整理成通知${'🌱' * 800}不应重放${'🍂' * 800}用简短中文';
      final source = await turns.createTurn(ChatTurn(
        groupId: groupId,
        status: ChatTurnStatus.running,
        userInput: input,
      ));
      final config = ChatConfig(
        systemPrompt: '',
        promptLocale: PromptLocale.chinese,
      );
      await service.applyActiveTurnCompaction(
        groupId: groupId,
        currentTurnId: source,
        currentTurnTranscript: [
          ChatEvent(
            turnId: source,
            groupId: groupId,
            sequence: 1,
            eventType: ChatEventType.userMessage,
            role: MessageRole.user,
            content: input,
          ),
        ],
        config: config,
        boundaryEventId: 1,
      );
      await turns.markCompleted(source, stopReason: 'auto_compacted_continue');
      final continuation = await turns.createTurn(ChatTurn(
        groupId: groupId,
        status: ChatTurnStatus.running,
        userInput: input,
      ));
      final state = await service.buildPlannerContextState(
        groupId: groupId,
        currentTurnId: continuation,
        currentTurnTranscript: const [],
        config: config,
      );
      expect(state.activeSnapshot!.summaryText, summary);
      final reminder = state.continuationReminder!.text;
      expect(reminder, contains('整理成通知🌱'));
      expect(reminder, contains('中间内容已省略'));
      expect(reminder, contains('🍂用简短中文'));
      expect(reminder, isNot(contains('不应重放')));
      expect(reminder, isNot(contains('\uFFFD')));
      expect(reminder.runes.length, lessThan(700));
      await storage.deleteGroup(groupId);
    });

    test(
        'applies active-turn compaction by persisting rolled summary and boundary',
        () async {
      final storage = DatabaseHelper(
        databaseName:
            'session_context_service_active_turn_compaction_apply_test.db',
      );
      final groupId = await storage.insertGroup(
        ChatGroup(
          title: 'Active Turn Compaction Apply',
        ),
      );
      final turnRepository = ChatTurnRepository(storage);
      final eventRepository = ChatEventRepository(storage);
      final snapshotRepository = SessionContextSnapshotRepository(storage);
      final previousTurnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.completed,
          userInput: '上一轮任务',
        ),
      );
      await eventRepository.appendUserMessage(
        turnId: previousTurnId,
        groupId: groupId,
        content: '历史用户消息',
      );
      await eventRepository.appendToolResult(
        turnId: previousTurnId,
        groupId: groupId,
        content: '历史工具结果',
        payloadJson: const {
          'toolName': 'search_chat_history',
          'status': 'success',
          'summary': '历史工具结果',
          'providerCallId': 'call_prev_1',
          'data': {
            'query': '历史上下文',
            'matchCount': 1,
          },
        },
      );

      final currentTurnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: '继续当前任务',
        ),
      );

      List<ChatMessage>? summarizedMessages;
      final service = SessionContextService(
        chatTurnRepository: turnRepository,
        chatEventRepository: eventRepository,
        snapshotRepository: snapshotRepository,
        chatStorage: storage,
        contextProjector: SessionContextProjector(),
        tokenBudgetService: _testTokenBudgetService(
          maxContextTokens: 300,
          reservedOutputTokens: 50,
          safetyMarginTokens: 20,
        ),
        summaryService: SessionSummaryService(
          summaryGenerator: (messages) async {
            summarizedMessages = List<ChatMessage>.from(messages);
            return '<summary>Current Work: continue task</summary>';
          },
        ),
        chatService: ChatService(llm: _FakeBaseLlm()),
      );

      final transcript = [
        ChatEvent(
          turnId: currentTurnId,
          groupId: groupId,
          sequence: 1,
          eventType: ChatEventType.userMessage,
          role: MessageRole.user,
          content: 'old user message before compaction',
        ),
        ChatEvent(
          turnId: currentTurnId,
          groupId: groupId,
          sequence: 2,
          eventType: ChatEventType.toolResult,
          role: MessageRole.assistant,
          content: '已执行联网搜索',
          payloadJson: const {
            'toolName': 'web_search',
            'status': 'success',
            'summary': '已执行联网搜索',
            'providerCallId': 'call_web_1',
            'data': {
              'query': 'Claude latest news 2026',
              'results': [
                {
                  'title': 'Claude latest update',
                  'url': 'https://example.com/claude-latest',
                  'snippet':
                      'a very long snippet used to push the current turn over the trigger threshold',
                },
              ],
            },
          },
        ),
        ChatEvent(
          turnId: currentTurnId,
          groupId: groupId,
          sequence: 3,
          eventType: ChatEventType.userInteractionResult,
          role: MessageRole.system,
          content: 'new event after compaction',
        ),
      ];

      final config = ChatConfig(
        systemPrompt: '你是一个助手',
        promptLocale: PromptLocale.chinese,
      );
      final plan = await service.planActiveTurnCompaction(
        groupId: groupId,
        currentTurnId: currentTurnId,
        currentTurnTranscript: transcript,
        config: config,
        boundaryEventId: 2,
      );
      final result = await service.applyActiveTurnCompaction(
        groupId: groupId,
        currentTurnId: currentTurnId,
        currentTurnTranscript: transcript,
        config: config,
        boundaryEventId: 2,
      );

      expect(result, isNotNull);
      expect(result!.coveredUntilTurnId, currentTurnId);
      expect(result.coveredUntilEventId, 2);
      expect(result.continuationUserInput, '继续当前任务');
      expect(result.didWriteBoundary, isTrue);

      expect(
        summarizedMessages?.skip(1).map((message) => message.text),
        containsAll([
          '历史用户消息',
          contains('search_chat_history'),
          'old user message before compaction',
          contains('web_search query: Claude latest news 2026'),
        ]),
      );

      final snapshot = await snapshotRepository.getLatestByGroup(groupId);
      expect(snapshot, isNotNull);
      expect(snapshot!.coveredUntilTurnId, currentTurnId);
      expect(snapshot.coveredUntilEventId, 2);
      expect(snapshot.summaryText, contains('Current Work'));
      expect(snapshot.summaryText, plan!.continuationSummaryText);
      expect(snapshot.summaryText, contains('继续当前任务'));
      expect(snapshot.summaryText, contains('仅供参考'));
      expect(
          snapshot.summaryText, isNot(contains('new event after compaction')));
      expect(
        snapshot.estimatedTokens,
        SessionTokenBudgetService().estimateTextTokens(snapshot.summaryText),
      );

      final events = await eventRepository.listEventsByGroup(groupId);
      expect(
        events.where(
            (event) => event.eventType == ChatEventType.contextCompacted),
        hasLength(1),
      );

      await storage.deleteGroup(groupId);
    });
  });
}

SessionTokenBudgetService _testTokenBudgetService({
  required int maxContextTokens,
  required int reservedOutputTokens,
  required int safetyMarginTokens,
}) {
  return SessionTokenBudgetService(
    modelBudgetRegistry: ModelBudgetRegistry(
      profiles: const {},
      familyProfiles: const {},
      fallbackProfile: ModelBudgetProfile(
        modelId: 'test-fallback',
        maxContextTokens: maxContextTokens,
        reservedOutputTokens: reservedOutputTokens,
        reasoningReserveTokens: 0,
        safetyMarginTokens: safetyMarginTokens,
        compactionConfig: const ContextCompactionConfig(
          autoCompactBufferTokens: 0,
        ),
      ),
    ),
  );
}

class _FakeBaseLlm extends BaseLLM {
  @override
  Map<String, dynamic> get config => const {};

  @override
  String getModelName(ChatConfig config) => 'runtime';

  @override
  Future<String> summarizeConversation(List<ChatMessage> messages) async {
    return '<summary>unused</summary>';
  }
}
