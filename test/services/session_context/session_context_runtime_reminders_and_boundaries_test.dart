import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/session/context_compaction_config.dart';
import 'package:ai_chat/models/session/model_budget_profile.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/repositories/session_context_snapshot_repository.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/model_budget_registry.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/services/prompt/runtime_user_context_service.dart';
import 'package:ai_chat/services/session_context_projector.dart';
import 'package:ai_chat/services/session_context_service.dart';
import 'package:ai_chat/services/session_summary_service.dart';
import 'package:ai_chat/services/session_token_budget_service.dart';
import 'package:flutter_test/flutter_test.dart';

import 'session_context_test_support.dart';

void main() {
  setUpAll(initSessionContextTestDatabase);

  group('SessionContextService', () {
    test(
        'refreshes planner time across midnight without replaying a date marker',
        () async {
      final storage = DatabaseHelper(
        databaseName: 'session_context_service_date_reminder_test.db',
      );
      final groupId = await storage.insertGroup(
        ChatGroup(title: 'Session Context Date Reminder'),
      );
      final turnRepository = ChatTurnRepository(storage);
      final eventRepository = ChatEventRepository(storage);
      final snapshotRepository = SessionContextSnapshotRepository(storage);
      const dateMarkerState = {
        'runtime_context': {
          'date_change_reminder':
              '<system-reminder>\nThe date has changed. Today\'s date is now 2026-04-25.\nDO NOT mention this to the user explicitly because they are already aware.\n</system-reminder>',
        },
      };
      final currentTurnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: '今天的最新新闻是什么',
          providerStateJson: dateMarkerState,
        ),
      );

      var now = DateTime.utc(2026, 4, 25, 23, 59, 59);
      final service = SessionContextService(
        chatTurnRepository: turnRepository,
        chatEventRepository: eventRepository,
        snapshotRepository: snapshotRepository,
        chatStorage: storage,
        contextProjector: SessionContextProjector(),
        tokenBudgetService: createTestTokenBudgetService(
          maxContextTokens: 10000,
          reservedOutputTokens: 1000,
          safetyMarginTokens: 500,
        ),
        summaryService: SessionSummaryService(
          summaryGenerator: (_) async => throw UnimplementedError(),
        ),
        chatService: ChatService(llm: FakeBaseLLM()),
        runtimeUserContextService: RuntimeUserContextService(
          nowProvider: () => now,
        ),
      );

      final transcript = [
        ChatEvent(
          turnId: currentTurnId,
          groupId: groupId,
          sequence: 1,
          eventType: ChatEventType.userMessage,
          role: MessageRole.user,
          content: '今天的最新新闻是什么',
        ),
      ];
      final config = ChatConfig(
        systemPrompt: '你是一个助手',
        promptLocale: PromptLocale.chinese,
      );
      Future<List<String>> plannerInputs() async {
        final iteration = await service.preparePlannerIteration(
          groupId: groupId,
          currentTurnId: currentTurnId,
          currentTurnTranscript: transcript,
          config: config,
        );
        return iteration.carriers
            .whereType<SyntheticCarrier>()
            .map((input) => input.content)
            .toList();
      }

      final beforeMidnight = await plannerInputs();
      expect(beforeMidnight.first, contains('2026-04-25T23:59:59+00:00'));
      now = DateTime.utc(2026, 4, 26, 0, 0, 2);
      final afterMidnight = await plannerInputs();
      expect(afterMidnight.first,
          contains('设备当前本地日期和时间为 2026-04-26T00:00:02+00:00。'));
      expect(afterMidnight.join('\n'), isNot(contains('2026-04-25')));
      expect(afterMidnight.last, '今天的最新新闻是什么');

      final messages = await service.buildPlannerMessages(
        groupId: groupId,
        currentTurnId: currentTurnId,
        currentTurnTranscript: transcript,
        config: config,
      );
      expect(messages.map((message) => message.text).join('\n'),
          isNot(contains('2026-04-25')));
      expect(messages.last.text, '今天的最新新闻是什么');
      expect(await eventRepository.listEventsByTurn(currentTurnId), isEmpty);
      expect((await turnRepository.getTurn(currentTurnId))?.providerStateJson,
          dateMarkerState);

      await storage.deleteGroup(groupId);
    });

    test('prepends workspace change reminder before current turn transcript',
        () async {
      final storage = DatabaseHelper(
        databaseName: 'session_context_service_workspace_reminder_test.db',
      );
      final groupId = await storage.insertGroup(
        ChatGroup(
          title: 'Session Context Workspace Reminder',
          workspaceId: 'ws_20260602_a3k9qx',
        ),
      );
      final turnRepository = ChatTurnRepository(storage);
      final eventRepository = ChatEventRepository(storage);
      final snapshotRepository = SessionContextSnapshotRepository(storage);
      final currentTurnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: '帮我继续处理这些文件',
          providerStateJson: const {
            'runtime_context': {
              'workspace_change_reminder':
                  '<system-reminder>\nThe current chat is now using workspace ws_20260602_a3k9qx.\nNew files for this chat should be created under /workspaces/ws_20260602_a3k9qx.\n</system-reminder>',
            },
          },
        ),
      );

      final service = SessionContextService(
        chatTurnRepository: turnRepository,
        chatEventRepository: eventRepository,
        snapshotRepository: snapshotRepository,
        chatStorage: storage,
        contextProjector: SessionContextProjector(),
        tokenBudgetService: createTestTokenBudgetService(
          maxContextTokens: 10000,
          reservedOutputTokens: 1000,
          safetyMarginTokens: 500,
        ),
        summaryService: SessionSummaryService(
          summaryGenerator: (_) async => throw UnimplementedError(),
        ),
        chatService: ChatService(llm: FakeBaseLLM()),
      );

      final plannerMessages = await service.buildPlannerMessages(
        groupId: groupId,
        currentTurnId: currentTurnId,
        currentTurnTranscript: [
          ChatEvent(
            turnId: currentTurnId,
            groupId: groupId,
            sequence: 1,
            eventType: ChatEventType.userMessage,
            role: MessageRole.user,
            content: '帮我继续处理这些文件',
          ),
        ],
        config: ChatConfig(systemPrompt: '你是一个助手'),
      );

      expect(plannerMessages.first.text, contains('# currentWorkspace'));
      expect(
        plannerMessages[1].text,
        contains('The current chat is now using workspace ws_20260602_a3k9qx.'),
      );
      expect(plannerMessages[2].text, '帮我继续处理这些文件');

      await storage.deleteGroup(groupId);
    });

    for (final reason in ['cancelled_by_user', 'app_process_interrupted']) {
      test(
          'interrupted history stays distinct across another turn and manual compaction ($reason)',
          () async {
        final storage = DatabaseHelper(
          databaseName: 'session_context_interrupted_$reason.db',
        );
        final groupId = await storage.insertGroup(ChatGroup(title: '中断后的会话'));
        addTearDown(() => storage.deleteGroup(groupId));
        final turns = ChatTurnRepository(storage);
        final events = ChatEventRepository(storage);
        final snapshots = SessionContextSnapshotRepository(storage);
        const goal = '阅读排练说明，帮我准备一份场地申请。';
        const update = '先别发出申请。';
        const evidence = '排练室限用四十分钟。';
        const privateReasoning = '仅供内部思考的片段';
        const falseAnswer = '申请已发出。';
        const intervening = '顺便解释一下合奏的含义。';
        const latest = '刚才的场地申请进行到哪里了？';

        Future<int> completed(String text) async {
          final id = await turns.createTurn(ChatTurn(
            groupId: groupId,
            status: ChatTurnStatus.completed,
            userInput: text,
          ));
          await events.appendUserMessage(
              groupId: groupId, turnId: id, content: text);
          return id;
        }

        await completed('前一轮已结束。');
        final stopped = await turns.createTurn(ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.cancelled,
          stopReason: reason,
          userInput: goal,
          finalResponseText: falseAnswer,
        ));
        await events.appendUserMessage(
            groupId: groupId, turnId: stopped, content: goal);
        await events.appendUserMessage(
          groupId: groupId,
          turnId: stopped,
          content: update,
          kind: ChatEventUserMessageKind.followUp,
        );
        await events.appendAssistantReasoningDelta(
          groupId: groupId,
          turnId: stopped,
          scope: 'planner',
          content: privateReasoning,
        );
        await events.appendToolResult(
          groupId: groupId,
          turnId: stopped,
          content: '已读取说明',
          payloadJson: const {
            'toolName': 'Read',
            'providerCallId': 'read-rehearsal-notes',
            'status': 'success',
            'data': {'content': evidence},
          },
        );
        // The interrupted turn never delivered a verified final answer. A
        // stale event must not reach the summary model as a delivered answer.
        await events.appendFinalAnswer(
          groupId: groupId,
          turnId: stopped,
          content: falseAnswer,
          payloadJson: const {'messageStatus': 'interrupted'},
        );
        await completed(intervening);
        final current = await turns.createTurn(ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: latest,
        ));
        final request = await events.appendUserMessage(
            groupId: groupId, turnId: current, content: latest);
        final summaries = <String>[];
        final service = SessionContextService(
          chatTurnRepository: turns,
          chatEventRepository: events,
          snapshotRepository: snapshots,
          chatStorage: storage,
          contextProjector: SessionContextProjector(),
          tokenBudgetService: createTestTokenBudgetService(
            maxContextTokens: 10000,
            reservedOutputTokens: 1000,
            safetyMarginTokens: 500,
          ),
          summaryService: SessionSummaryService(
            summaryGenerator: (messages) async {
              summaries.add(messages.map((m) => m.text).join('\n'));
              return '<summary>任务已中断。$goal$update$evidence</summary>';
            },
          ),
          chatService: ChatService(llm: FakeBaseLLM()),
        );

        Future<String> requestText() async {
          final carriers = await service.buildPlannerCarriers(
            groupId: groupId,
            currentTurnId: current,
            currentTurnTranscript: [request],
            config: ChatConfig(systemPrompt: ''),
          );
          expect(carriers.whereType<RawAssistantCarrier>(), isEmpty);
          final synthetic = carriers.whereType<SyntheticCarrier>();
          expect(synthetic.where((c) => c.role == SyntheticRole.toolResult),
              isEmpty);
          return synthetic.map((c) => c.content).join('\n');
        }

        void expectSafeHistory(String text) {
          for (final fact in [goal, update, evidence]) {
            expect(countOccurrences(text, fact), 1, reason: fact);
          }
          expect(text, isNot(contains(privateReasoning)));
          expect(text, isNot(contains(falseAnswer)));
        }

        final before = await requestText();
        expect(summaries, isEmpty);
        expectSafeHistory(before);
        expect(countOccurrences(before, '<interrupted-turn'), 1);
        expect(before.indexOf(goal), lessThan(before.indexOf(intervening)));
        expect(before.indexOf(intervening), lessThan(before.indexOf(latest)));

        final compacted = await service.compactCompletedHistoryForGroup(
          groupId: groupId,
          keepRecentCompletedTurns: 1,
        );
        expect(compacted.didCompactHistory, isTrue);
        expect(compacted.snapshot?.coveredUntilTurnId, stopped);
        expectSafeHistory(summaries.single);
        expect(summaries.single, contains('<interrupted-turn'));
        expect(summaries.single, isNot(contains(intervening)));
        expect(summaries.single, isNot(contains(latest)));

        final after = await requestText();
        expectSafeHistory(after);
        expect(after, contains('<conversation-summary>'));
        expect(after, isNot(contains('<interrupted-turn')));
        expect(countOccurrences(after, intervening), 1);
        expect(countOccurrences(after, latest), 1);
        expect(after.indexOf(goal), lessThan(after.indexOf(intervening)));
        expect(after.indexOf(intervening), lessThan(after.indexOf(latest)));
      });
    }

    test('keeps current turn separate from recent completed turns', () async {
      final storage = DatabaseHelper(
        databaseName:
            'session_context_service_no_duplicate_current_turn_test.db',
      );
      final groupId = await storage.insertGroup(
        ChatGroup(title: 'Session Context Current Turn Boundary'),
      );
      final turnRepository = ChatTurnRepository(storage);
      final eventRepository = ChatEventRepository(storage);
      final snapshotRepository = SessionContextSnapshotRepository(storage);

      final previousTurnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.completed,
          userInput: 'turn-29-user',
        ),
      );
      await eventRepository.appendUserMessage(
        turnId: previousTurnId,
        groupId: groupId,
        content: 'turn-29-user',
      );

      // A failed or unfinished history entry has no verified answer. The
      // current turn is assembled separately, even while it is running.
      for (final status in [
        ChatTurnStatus.failed,
        ChatTurnStatus.cancelled,
        ChatTurnStatus.running,
      ]) {
        final prompt = 'exclude-${status.name}';
        final id = await turnRepository.createTurn(
          ChatTurn(groupId: groupId, status: status, userInput: prompt),
        );
        await eventRepository.appendUserMessage(
          turnId: id,
          groupId: groupId,
          content: prompt,
        );
      }

      final currentTurnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: 'turn-30-user',
        ),
      );

      final service = SessionContextService(
        chatTurnRepository: turnRepository,
        chatEventRepository: eventRepository,
        snapshotRepository: snapshotRepository,
        chatStorage: storage,
        contextProjector: SessionContextProjector(),
        tokenBudgetService: SessionTokenBudgetService(
          modelBudgetRegistry: ModelBudgetRegistry(
            profiles: {
              'gpt-5.4': const ModelBudgetProfile(
                modelId: 'gpt-5.4',
                maxContextTokens: 10000,
                reservedOutputTokens: 1000,
                reasoningReserveTokens: 500,
                safetyMarginTokens: 500,
                compactionConfig: ContextCompactionConfig(),
              ),
            },
          ),
        ),
        summaryService: SessionSummaryService(
          summaryGenerator: (_) async => throw UnimplementedError(),
        ),
        chatService: ChatService(llm: FakeBaseLLM()),
      );

      final plannerMessages = await service.buildPlannerMessages(
        groupId: groupId,
        currentTurnId: currentTurnId,
        currentTurnTranscript: [
          ChatEvent(
            turnId: currentTurnId,
            groupId: groupId,
            sequence: 1,
            eventType: ChatEventType.userMessage,
            role: MessageRole.user,
            content: 'turn-30-user',
          ),
        ],
        config: ChatConfig(systemPrompt: '你是一个助手'),
      );

      final combined =
          plannerMessages.map((message) => message.text).join('\n');
      expect(countOccurrences(combined, 'turn-30-user'), 1);
      expect(combined, contains('turn-29-user'));
      expect(combined, isNot(contains('exclude-')));

      await storage.deleteGroup(groupId);
    });

    test('caps recent completed turns by configured count and ratio', () async {
      final storage = DatabaseHelper(
        databaseName: 'session_context_service_recent_ratio_limit_test.db',
      );
      final groupId = await storage.insertGroup(
        ChatGroup(title: 'Session Context Recent Ratio Limit'),
      );
      final turnRepository = ChatTurnRepository(storage);
      final eventRepository = ChatEventRepository(storage);
      final snapshotRepository = SessionContextSnapshotRepository(storage);

      Future<int> createCompletedTurn(String text) async {
        final turnId = await turnRepository.createTurn(
          ChatTurn(
            groupId: groupId,
            status: ChatTurnStatus.completed,
            userInput: text,
          ),
        );
        await eventRepository.appendUserMessage(
          turnId: turnId,
          groupId: groupId,
          content: text,
        );
        return turnId;
      }

      await createCompletedTurn('turn-1 old context that should be summarized');
      final secondTurnId = await createCompletedTurn(
          'turn-2 also old context that should be summarized');
      await createCompletedTurn(
          'turn-3 previous completed turn that must remain');

      final currentTurnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: 'turn-4 current',
        ),
      );

      final service = SessionContextService(
        chatTurnRepository: turnRepository,
        chatEventRepository: eventRepository,
        snapshotRepository: snapshotRepository,
        chatStorage: storage,
        contextProjector: SessionContextProjector(),
        tokenBudgetService: SessionTokenBudgetService(
          modelBudgetRegistry: ModelBudgetRegistry(
            profiles: {
              'gpt-5.4': const ModelBudgetProfile(
                modelId: 'gpt-5.4',
                maxContextTokens: 300,
                reservedOutputTokens: 100,
                reasoningReserveTokens: 50,
                safetyMarginTokens: 80,
                compactionConfig: ContextCompactionConfig(
                  postCompressionHistoryRatio: 0.15,
                  defaultRecentCompletedTurns: 3,
                  recentTurnsMaxRatio: 0.10,
                  minRecentCompletedTurns: 1,
                ),
              ),
            },
          ),
        ),
        summaryService: SessionSummaryService(
          summaryGenerator: (messages) async {
            final combined = messages.map((item) => item.text).join('\n');
            expect(combined, contains('turn-1 old context'));
            expect(combined, contains('turn-2 also old context'));
            return '''
当前目标：保留最近 completed turn
已确认事实：旧历史进入 summary
用户偏好/限制：无
已确认决策：recent turns 需要压缩
已否决方案：无
重要工具结论：无
未完成事项：继续处理 turn-4
风险与下一步：观察 recent ratio
''';
          },
        ),
        chatService: ChatService(llm: FakeBaseLLM()),
      );

      final plannerMessages = await service.buildPlannerMessages(
        groupId: groupId,
        currentTurnId: currentTurnId,
        currentTurnTranscript: [
          ChatEvent(
            turnId: currentTurnId,
            groupId: groupId,
            sequence: 1,
            eventType: ChatEventType.userMessage,
            role: MessageRole.user,
            content: 'turn-4 current',
          ),
        ],
        config: ChatConfig(systemPrompt: '你是一个助手'),
      );

      final combined =
          plannerMessages.map((message) => message.text).join('\n');
      expect(combined,
          contains('turn-3 previous completed turn that must remain'));
      expect(combined, isNot(contains('turn-2 also old context')));
      expect(combined, isNot(contains('turn-1 old context')));

      final snapshot = await snapshotRepository.getLatestByGroup(groupId);
      expect(snapshot, isNotNull);
      expect(snapshot!.coveredUntilTurnId, secondTurnId);

      await storage.deleteGroup(groupId);
    });

    test('keeps conversation running when summary generation fails', () async {
      final storage = DatabaseHelper(
        databaseName:
            'session_context_service_summary_failure_fallback_test.db',
      );
      final groupId = await storage.insertGroup(
        ChatGroup(title: 'Session Context Summary Failure Fallback'),
      );
      final turnRepository = ChatTurnRepository(storage);
      final eventRepository = ChatEventRepository(storage);
      final snapshotRepository = SessionContextSnapshotRepository(storage);

      Future<void> createCompletedTurn(String text) async {
        final turnId = await turnRepository.createTurn(
          ChatTurn(
            groupId: groupId,
            status: ChatTurnStatus.completed,
            userInput: text,
          ),
        );
        await eventRepository.appendUserMessage(
          turnId: turnId,
          groupId: groupId,
          content: text,
        );
      }

      await createCompletedTurn(
          'old-turn-1 with long history payload to force compaction');
      await createCompletedTurn(
          'old-turn-2 with long history payload to force compaction');
      await createCompletedTurn(
          'old-turn-3 with long history payload to force compaction');

      final currentTurnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: 'current-turn',
        ),
      );

      final service = SessionContextService(
        chatTurnRepository: turnRepository,
        chatEventRepository: eventRepository,
        snapshotRepository: snapshotRepository,
        chatStorage: storage,
        contextProjector: SessionContextProjector(),
        tokenBudgetService: createTestTokenBudgetService(
          maxContextTokens: 120,
          reservedOutputTokens: 20,
          safetyMarginTokens: 10,
        ),
        summaryService: SessionSummaryService(
          summaryGenerator: (_) async =>
              throw StateError('session_summary_empty'),
        ),
        chatService: ChatService(llm: FakeBaseLLM()),
      );

      final plannerMessages = await service.buildPlannerMessages(
        groupId: groupId,
        currentTurnId: currentTurnId,
        currentTurnTranscript: [
          ChatEvent(
            turnId: currentTurnId,
            groupId: groupId,
            sequence: 1,
            eventType: ChatEventType.userMessage,
            role: MessageRole.user,
            content: 'current-turn',
          ),
        ],
        config: ChatConfig(systemPrompt: '你是一个助手'),
      );

      final snapshot = await snapshotRepository.getLatestByGroup(groupId);
      final combined =
          plannerMessages.map((message) => message.text).join('\n');
      expect(snapshot, isNull);
      expect(combined, contains('old-turn-1'));
      expect(combined, contains('old-turn-2'));
      expect(combined, contains('old-turn-3'));
      expect(combined, contains('current-turn'));

      await storage.deleteGroup(groupId);
    });
  });
}
