import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/llm/base_llm.dart';
import 'package:ai_chat/models/agent/planner_tool_option.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/session/context_compaction_config.dart';
import 'package:ai_chat/models/session/model_budget_profile.dart';
import 'package:ai_chat/models/session/session_context_snapshot.dart';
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
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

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
      final previousTurnId = await turnRepository.createTurn(ChatTurn(
        groupId: groupId,
        status: ChatTurnStatus.completed,
        userInput: '之前关注的新闻主题',
      ));
      await eventRepository.appendUserMessage(
        turnId: previousTurnId,
        groupId: groupId,
        content: '之前关注的新闻主题',
      );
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
        tokenBudgetService: _testTokenBudgetService(
          maxContextTokens: 10000,
          reservedOutputTokens: 1000,
          safetyMarginTokens: 500,
        ),
        summaryService: SessionSummaryService(
          summaryGenerator: (_) async => throw UnimplementedError(),
        ),
        chatService: ChatService(llm: _FakeBaseLlm()),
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
      Future<List<PlannerContextCarrier>> plannerInputs() async {
        final iteration = await service.preparePlannerIteration(
          groupId: groupId,
          currentTurnId: currentTurnId,
          currentTurnTranscript: transcript,
          config: config,
        );
        return iteration.carriers;
      }

      final beforeMidnight = await plannerInputs();
      final originalPrefix = beforeMidnight
          .take(beforeMidnight.length - 1)
          .cast<SyntheticCarrier>()
          .map((input) => (input.role, input.content))
          .toList();
      expect(
          originalPrefix.map((input) => input.$2),
          containsAllInOrder([
            '之前关注的新闻主题',
            '今天的最新新闻是什么',
          ]));
      expect((beforeMidnight.last as SyntheticCarrier).content,
          contains('2026-04-25T23:59:59+00:00'));

      const assistantReply = {
        'role': 'assistant',
        'tool_calls': [
          {
            'id': 'call_topic',
            'type': 'function',
            'function': {'name': 'AskUserQuestion', 'arguments': '{}'},
          },
        ],
      };
      transcript.addAll([
        ChatEvent(
          turnId: currentTurnId,
          groupId: groupId,
          sequence: 2,
          eventType: ChatEventType.assistantTurnSnapshot,
          role: MessageRole.assistant,
          payloadJson: const {
            'apiStyle': 'openaiChatCompletions',
            'rawAssistantMessage': assistantReply,
          },
        ),
        ChatEvent(
          turnId: currentTurnId,
          groupId: groupId,
          sequence: 3,
          eventType: ChatEventType.userInteractionResult,
          role: MessageRole.user,
          content: '体育新闻',
          payloadJson: const {'providerCallId': 'call_topic'},
        ),
      ]);
      now = DateTime.utc(2026, 4, 26, 0, 0, 2);
      final afterMidnight = await plannerInputs();
      expect(
        afterMidnight
            .take(originalPrefix.length)
            .cast<SyntheticCarrier>()
            .map((input) => (input.role, input.content)),
        originalPrefix,
      );
      final resumed = afterMidnight.skip(originalPrefix.length).toList();
      expect(resumed, hasLength(3));
      expect((resumed[0] as RawAssistantCarrier).rawJson, assistantReply);
      final interaction = resumed[1] as SyntheticCarrier;
      expect(interaction.role, SyntheticRole.toolResult);
      expect(interaction.toolCallId, 'call_topic');
      expect(interaction.content, '体育新闻');
      final timeReminder = resumed.last as SyntheticCarrier;
      expect(timeReminder.isRuntimeReminder, isTrue);
      expect(timeReminder.content,
          contains('设备当前本地日期和时间为 2026-04-26T00:00:02+00:00。'));

      final messages = await service.buildPlannerMessages(
        groupId: groupId,
        currentTurnId: currentTurnId,
        currentTurnTranscript: transcript,
        config: config,
      );
      expect(messages.map((message) => message.text).join('\n'),
          isNot(contains('2026-04-25')));
      expect(messages.last.text, contains('2026-04-26T00:00:02+00:00'));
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
        tokenBudgetService: _testTokenBudgetService(
          maxContextTokens: 10000,
          reservedOutputTokens: 1000,
          safetyMarginTokens: 500,
        ),
        summaryService: SessionSummaryService(
          summaryGenerator: (_) async => throw UnimplementedError(),
        ),
        chatService: ChatService(llm: _FakeBaseLlm()),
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

    test('does not eagerly create snapshot when budget pressure is low',
        () async {
      final storage = DatabaseHelper(
        databaseName: 'session_context_service_no_eager_summary_test.db',
      );
      final groupId = await storage.insertGroup(
        ChatGroup(title: 'Session Context No Eager Summary'),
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

      for (var i = 1; i <= 7; i += 1) {
        await createCompletedTurn('completed-turn-$i');
      }

      final currentTurnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: 'current-turn',
        ),
      );

      var summaryCalls = 0;
      final service = SessionContextService(
        chatTurnRepository: turnRepository,
        chatEventRepository: eventRepository,
        snapshotRepository: snapshotRepository,
        chatStorage: storage,
        contextProjector: SessionContextProjector(),
        tokenBudgetService: _testTokenBudgetService(
          maxContextTokens: 10000,
          reservedOutputTokens: 1000,
          safetyMarginTokens: 500,
        ),
        summaryService: SessionSummaryService(
          summaryGenerator: (_) async {
            summaryCalls += 1;
            return 'unexpected';
          },
        ),
        chatService: ChatService(llm: _FakeBaseLlm()),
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
      expect(summaryCalls, 0);
      expect(snapshot, isNull);
      expect(
        plannerMessages.map((message) => message.text).join('\n'),
        contains('completed-turn-1'),
      );
      expect(
        plannerMessages.map((message) => message.text).join('\n'),
        contains('completed-turn-7'),
      );

      await storage.deleteGroup(groupId);
    });

    test(
        'compresses older completed turns into a snapshot when budget pressure is high',
        () async {
      final storage = DatabaseHelper(
        databaseName: 'session_context_service_compress_test.db',
      );
      final groupId = await storage.insertGroup(
        ChatGroup(title: 'Session Context Compress'),
      );
      final turnRepository = ChatTurnRepository(storage);
      final eventRepository = ChatEventRepository(storage);
      final snapshotRepository = SessionContextSnapshotRepository(storage);
      final historicalTurnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.completed,
          userInput: '更早历史 turn',
        ),
      );
      final recentTurnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.completed,
          userInput: '最近历史 turn',
        ),
      );
      final currentTurnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: '继续',
        ),
      );

      await eventRepository.appendUserMessage(
        turnId: historicalTurnId,
        groupId: groupId,
        content: '我们要实现 Session 上下文管理，并且必须按 token budget 压缩，这是更早的历史。',
      );
      await eventRepository.appendToolResult(
        turnId: historicalTurnId,
        groupId: groupId,
        content: '结果摘要：需要在接近上限时自动触发压缩',
      );
      await eventRepository.appendUserMessage(
        turnId: recentTurnId,
        groupId: groupId,
        content: '最近历史：前一个 completed turn 应该保留原文',
      );

      final service = SessionContextService(
        chatTurnRepository: turnRepository,
        chatEventRepository: eventRepository,
        snapshotRepository: snapshotRepository,
        chatStorage: storage,
        contextProjector: SessionContextProjector(),
        tokenBudgetService: _testTokenBudgetService(
          maxContextTokens: 100,
          reservedOutputTokens: 20,
          safetyMarginTokens: 10,
        ),
        summaryService: SessionSummaryService(
          summaryGenerator: (_) async => '''
当前目标：实现 Session 上下文管理
已确认事实：需要按 token budget 自动压缩
用户偏好/限制：无
重要工具结论：接近上限时应自动触发压缩
未完成事项：接入 TurnHarness
风险与下一步：验证 snapshot 边界
''',
        ),
        chatService: ChatService(llm: _FakeBaseLlm()),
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
            content: '继续',
          ),
        ],
        config: ChatConfig(systemPrompt: '你是一个助手'),
      );

      final snapshot = await snapshotRepository.getLatestByGroup(groupId);
      expect(snapshot, isNotNull);
      expect(snapshot!.coveredUntilTurnId, historicalTurnId);
      expect(plannerMessages.last.text, contains('# currentDate'));
      final summaryMessage = plannerMessages.firstWhere(
        (message) => message.text.contains('已确认事实：需要按 token budget 自动压缩'),
      );
      expect(summaryMessage.role, MessageRole.user);
      expect(
        plannerMessages.map((message) => message.text).join('\n'),
        contains('最近历史：前一个 completed turn 应该保留原文'),
      );
      expect(plannerMessages[plannerMessages.length - 2].text, '继续');

      await storage.deleteGroup(groupId);
    });

    test(
        'manual compact rolls completed history into snapshot and keeps recent tail',
        () async {
      final storage = DatabaseHelper(
        databaseName: 'session_context_service_manual_compact_test.db',
      );
      final groupId = await storage.insertGroup(
        ChatGroup(
          title: 'Session Context Manual Compact',
        ),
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

      final olderTurnId = await createCompletedTurn('older completed turn');
      await createCompletedTurn('recent completed turn');

      final service = SessionContextService(
        chatTurnRepository: turnRepository,
        chatEventRepository: eventRepository,
        snapshotRepository: snapshotRepository,
        chatStorage: storage,
        contextProjector: SessionContextProjector(),
        tokenBudgetService: _testTokenBudgetService(
          maxContextTokens: 10000,
          reservedOutputTokens: 1000,
          safetyMarginTokens: 500,
        ),
        summaryService: SessionSummaryService(
          summaryGenerator: (_) async => '''
当前目标：手动压缩会话
已确认事实：older completed turn 已经折叠
用户偏好/限制：保留最近一轮
已确认决策：无
已否决方案：无
文件/工具/代码结论：无
错误与修正：无
未完成事项：继续对话
当前进展：已生成手动 compact 摘要
下一步：继续基于摘要工作
''',
        ),
        chatService: ChatService(llm: _FakeBaseLlm()),
      );

      final result = await service.compactCompletedHistoryForGroup(
        groupId: groupId,
        keepRecentCompletedTurns: 1,
      );

      expect(result.didCompactHistory, isTrue);
      expect(result.snapshot, isNotNull);
      expect(result.snapshot!.summaryText, contains('当前目标：手动压缩会话'));
      expect(result.snapshot!.coveredUntilTurnId, olderTurnId);
      final persistedMessages = await storage.getMessagesByGroup(groupId);
      final boundaryMessages = persistedMessages
          .where(
            (message) =>
                message.contentType == MessageContentType.contextBoundary,
          )
          .toList(growable: false);
      expect(boundaryMessages, hasLength(1));
      expect(boundaryMessages.single.text, '已压缩历史上下文');

      await storage.deleteGroup(groupId);
    });

    test(
        'keeps only post-boundary suffix from partially compacted current turn',
        () async {
      final storage = DatabaseHelper(
        databaseName: 'session_context_service_partial_turn_suffix_test.db',
      );
      final groupId = await storage.insertGroup(
        ChatGroup(
          title: 'Session Context Partial Turn Suffix',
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

      final earlyUserEvent = ChatEvent(
        turnId: currentTurnId,
        groupId: groupId,
        sequence: 1,
        eventType: ChatEventType.userMessage,
        role: MessageRole.user,
        content: 'old user message before compaction',
      );
      final compactedToolResultEvent = ChatEvent(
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
          'data': {
            'query': 'Claude latest news 2026',
            'results': [
              {
                'title': 'Claude latest update',
                'url': 'https://example.com/claude-latest',
                'snippet': 'first result snippet',
              },
            ],
          },
        },
      );
      final retainedUserInteractionEvent = ChatEvent(
        turnId: currentTurnId,
        groupId: groupId,
        sequence: 3,
        eventType: ChatEventType.userInteractionResult,
        role: MessageRole.user,
        content: 'new event after compaction',
        payloadJson: const {
          'providerCallId': 'call_after_compaction',
          'answer': 'Android',
        },
      );

      await snapshotRepository.upsertLatest(
        SessionContextSnapshot(
          groupId: groupId,
          summaryText: 'summary',
          coveredUntilTurnId: currentTurnId,
          coveredUntilEventId: 2,
          estimatedTokens: 50,
        ),
      );

      final service = SessionContextService(
        chatTurnRepository: turnRepository,
        chatEventRepository: eventRepository,
        snapshotRepository: snapshotRepository,
        chatStorage: storage,
        contextProjector: SessionContextProjector(),
        tokenBudgetService: _testTokenBudgetService(
          maxContextTokens: 10000,
          reservedOutputTokens: 1000,
          safetyMarginTokens: 500,
        ),
        summaryService: SessionSummaryService(
          summaryGenerator: (_) async => throw UnimplementedError(),
        ),
        chatService: ChatService(llm: _FakeBaseLlm()),
      );

      final state = await service.buildPlannerContextState(
        groupId: groupId,
        currentTurnId: currentTurnId,
        currentTurnTranscript: [
          earlyUserEvent,
          compactedToolResultEvent,
          retainedUserInteractionEvent,
        ],
        config: ChatConfig(systemPrompt: '你是一个助手'),
      );

      final joined = state.currentTurnMessages.map((m) => m.text).join('\n');
      expect(joined, isNot(contains('old user message before compaction')));
      expect(joined, isNot(contains('Claude latest news 2026')));
      expect(joined, contains('new event after compaction'));

      await storage.deleteGroup(groupId);
    });

    test('retains the most recent turns while compressing older history',
        () async {
      final storage = DatabaseHelper(
        databaseName: 'session_context_service_recent_working_set_test.db',
      );
      final groupId = await storage.insertGroup(
        ChatGroup(title: 'Session Context Recent Working Set'),
      );
      final turnRepository = ChatTurnRepository(storage);
      final eventRepository = ChatEventRepository(storage);
      final snapshotRepository = SessionContextSnapshotRepository(storage);

      Future<int> createHistoricalTurn(String userText, String toolText) async {
        final turnId = await turnRepository.createTurn(
          ChatTurn(
            groupId: groupId,
            status: ChatTurnStatus.completed,
            userInput: userText,
          ),
        );
        await eventRepository.appendUserMessage(
          turnId: turnId,
          groupId: groupId,
          content: userText,
        );
        await eventRepository.appendToolResult(
          turnId: turnId,
          groupId: groupId,
          content: toolText,
        );
        return turnId;
      }

      await createHistoricalTurn(
        '旧需求：先完成数据库 schema 调整，并补一段很长的历史讨论以模拟被压缩的早期上下文。'
            '这部分信息主要用于测试 token budget 压力下的旧历史折叠行为。',
        '旧结论：需要补 migration 和 snapshot table，并记录数据库升级边界、回填策略、'
            '历史兼容处理范围等较长文本。',
      );
      await createHistoricalTurn(
        '中间需求：补 Planner 接入点说明，同时补一段较长说明来抬高中间 turn 的 token 成本，'
            '确保需要压缩的前缀不只是一条很短消息。',
        '中间结论：TurnHarness 负责组织 current turn transcript，并且需要把 tool result、'
            'assistant question prompt、user interaction result 做紧凑投影。',
      );
      final recentTurnId = await createHistoricalTurn(
        '最近需求：确认 recent working set 应保留哪些 turn',
        '最近结论：要优先保留最近 turn，再压缩更老部分',
      );

      final currentTurnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: '继续完善 token-aware working set',
        ),
      );

      final service = SessionContextService(
        chatTurnRepository: turnRepository,
        chatEventRepository: eventRepository,
        snapshotRepository: snapshotRepository,
        chatStorage: storage,
        contextProjector: SessionContextProjector(),
        tokenBudgetService: _testTokenBudgetService(
          maxContextTokens: 420,
          reservedOutputTokens: 140,
          safetyMarginTokens: 80,
        ),
        summaryService: SessionSummaryService(
          summaryGenerator: (messages) async {
            final combined = messages.map((item) => item.text).join('\n');
            expect(combined, contains('旧需求'));
            expect(combined, contains('中间需求'));
            expect(combined, isNot(contains('最近需求')));
            return '''
当前目标：完成 Session 上下文管理
已确认事实：旧历史已经被压缩为 snapshot
用户偏好/限制：优先保留最近 turns
重要工具结论：需要 token-aware working set
未完成事项：继续验证保留边界
风险与下一步：观察 snapshot 覆盖范围
''';
          },
        ),
        chatService: ChatService(llm: _FakeBaseLlm()),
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
            content: '继续完善 token-aware working set',
          ),
        ],
        config: ChatConfig(systemPrompt: '你是一个助手'),
      );

      final snapshot = await snapshotRepository.getLatestByGroup(groupId);
      expect(snapshot, isNotNull);
      expect(snapshot!.coveredUntilTurnId, lessThan(recentTurnId));
      final summaryMessage = plannerMessages.firstWhere(
        (message) => message.text.contains('已确认事实：旧历史已经被压缩为 snapshot'),
      );
      expect(summaryMessage.role, MessageRole.user);

      final plannerCarriers = await service.buildPlannerCarriers(
        groupId: groupId,
        currentTurnId: currentTurnId,
        currentTurnTranscript: [
          ChatEvent(
            turnId: currentTurnId,
            groupId: groupId,
            sequence: 1,
            eventType: ChatEventType.userMessage,
            role: MessageRole.user,
            content: '继续完善 token-aware working set',
          ),
        ],
        config: ChatConfig(systemPrompt: '你是一个助手'),
      );
      final summaryCarrier =
          plannerCarriers.whereType<SyntheticCarrier>().firstWhere(
                (carrier) => carrier.content.contains('旧历史已经被压缩为 snapshot'),
              );
      expect(summaryCarrier.role, SyntheticRole.user);

      expect(plannerMessages.last.text, contains('# currentDate'));
      expect(
        plannerMessages.map((message) => message.text).join('\n'),
        contains('最近需求：确认 recent working set 应保留哪些 turn'),
      );
      expect(
        plannerMessages.map((message) => message.text).join('\n'),
        isNot(contains('旧需求：先完成数据库 schema 调整')),
      );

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
          tokenBudgetService: _testTokenBudgetService(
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
          chatService: ChatService(llm: _FakeBaseLlm()),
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
            expect(_countOccurrences(text, fact), 1, reason: fact);
          }
          expect(text, isNot(contains(privateReasoning)));
          expect(text, isNot(contains(falseAnswer)));
        }

        final before = await requestText();
        expect(summaries, isEmpty);
        expectSafeHistory(before);
        expect(_countOccurrences(before, '<interrupted-turn'), 1);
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
        expect(_countOccurrences(after, intervening), 1);
        expect(_countOccurrences(after, latest), 1);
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
        chatService: ChatService(llm: _FakeBaseLlm()),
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
      expect(_countOccurrences(combined, 'turn-30-user'), 1);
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
        chatService: ChatService(llm: _FakeBaseLlm()),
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
        tokenBudgetService: _testTokenBudgetService(
          maxContextTokens: 120,
          reservedOutputTokens: 20,
          safetyMarginTokens: 10,
        ),
        summaryService: SessionSummaryService(
          summaryGenerator: (_) async =>
              throw StateError('session_summary_empty'),
        ),
        chatService: ChatService(llm: _FakeBaseLlm()),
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

    test(
        'buildPlannerCarriers projects assistantTurnSnapshot to RawAssistantCarrier '
        'and userInteractionResult to toolResult', () async {
      final storage = DatabaseHelper(
        databaseName: 'session_context_service_carriers_test.db',
      );
      final groupId = await storage.insertGroup(
        ChatGroup(
          title: 'carriers',
        ),
      );
      final turnRepository = ChatTurnRepository(storage);
      final eventRepository = ChatEventRepository(storage);
      final snapshotRepository = SessionContextSnapshotRepository(storage);

      final pastTurnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.completed,
          userInput: 'q',
        ),
      );
      await eventRepository.appendUserMessage(
        turnId: pastTurnId,
        groupId: groupId,
        content: 'q',
      );
      await eventRepository.appendAssistantTurnSnapshot(
        turnId: pastTurnId,
        groupId: groupId,
        apiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        rawAssistantMessageJson: const {
          'role': 'assistant',
          'content': 'past response',
          'reasoning_content': 'past reasoning',
        },
      );

      final currentTurnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: '继续',
        ),
      );

      final service = SessionContextService(
        chatTurnRepository: turnRepository,
        chatEventRepository: eventRepository,
        snapshotRepository: snapshotRepository,
        chatStorage: storage,
        contextProjector: SessionContextProjector(),
        tokenBudgetService: _testTokenBudgetService(
          maxContextTokens: 10000,
          reservedOutputTokens: 1000,
          safetyMarginTokens: 500,
        ),
        summaryService: SessionSummaryService(
          summaryGenerator: (_) async => throw UnimplementedError(),
        ),
        chatService: ChatService(llm: _FakeBaseLlm()),
      );

      final carriers = await service.buildPlannerCarriers(
        groupId: groupId,
        currentTurnId: currentTurnId,
        currentTurnTranscript: [
          ChatEvent(
            turnId: currentTurnId,
            groupId: groupId,
            sequence: 1,
            eventType: ChatEventType.userMessage,
            role: MessageRole.user,
            content: '继续',
          ),
          ChatEvent(
            turnId: currentTurnId,
            groupId: groupId,
            sequence: 2,
            eventType: ChatEventType.userInteractionResult,
            role: MessageRole.system,
            content: 'Android',
            payloadJson: const {'providerCallId': 'call_ask_1'},
          ),
        ],
        config: ChatConfig(systemPrompt: '你是助手'),
      );

      final rawCarriers = carriers.whereType<RawAssistantCarrier>().toList();
      expect(rawCarriers, hasLength(1));
      expect(rawCarriers.single.rawJson['content'], 'past response');
      expect(rawCarriers.single.rawJson['reasoning_content'], 'past reasoning');

      final toolResults = carriers
          .whereType<SyntheticCarrier>()
          .where((c) => c.role == SyntheticRole.toolResult)
          .toList();
      expect(toolResults, hasLength(1));
      expect(toolResults.single.toolCallId, 'call_ask_1');
      expect(toolResults.single.content, 'Android');

      await storage.deleteGroup(groupId);
    });

    test(
        'buildPlannerCarriers projects structured web search payload into tool result carrier',
        () async {
      final storage = DatabaseHelper(
        databaseName: 'session_context_service_web_search_carrier_test.db',
      );
      final groupId = await storage.insertGroup(
        ChatGroup(
          title: 'web search carrier',
        ),
      );
      final turnRepository = ChatTurnRepository(storage);
      final eventRepository = ChatEventRepository(storage);
      final snapshotRepository = SessionContextSnapshotRepository(storage);

      final currentTurnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: '搜索 Claude 最新新闻',
        ),
      );

      final service = SessionContextService(
        chatTurnRepository: turnRepository,
        chatEventRepository: eventRepository,
        snapshotRepository: snapshotRepository,
        chatStorage: storage,
        contextProjector: SessionContextProjector(),
        tokenBudgetService: _testTokenBudgetService(
          maxContextTokens: 10000,
          reservedOutputTokens: 1000,
          safetyMarginTokens: 500,
        ),
        summaryService: SessionSummaryService(
          summaryGenerator: (_) async => throw UnimplementedError(),
        ),
        chatService: ChatService(llm: _FakeBaseLlm()),
      );

      final carriers = await service.buildPlannerCarriers(
        groupId: groupId,
        currentTurnId: currentTurnId,
        currentTurnTranscript: [
          ChatEvent(
            turnId: currentTurnId,
            groupId: groupId,
            sequence: 1,
            eventType: ChatEventType.userMessage,
            role: MessageRole.user,
            content: '搜索 Claude 最新新闻',
          ),
          ChatEvent(
            turnId: currentTurnId,
            groupId: groupId,
            sequence: 2,
            eventType: ChatEventType.assistantTurnSnapshot,
            role: MessageRole.assistant,
            payloadJson: const {
              'apiStyle': 'anthropicMessages',
              'rawAssistantMessage': {
                'role': 'assistant',
                'content': [
                  {
                    'type': 'tool_use',
                    'id': 'call_web_1',
                    'name': 'web_search',
                    'input': {'query': 'Claude latest news 2026'},
                  },
                ],
              },
            },
          ),
          ChatEvent(
            turnId: currentTurnId,
            groupId: groupId,
            sequence: 3,
            eventType: ChatEventType.toolResult,
            role: MessageRole.system,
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
                    'title': 'Claude Updates by Anthropic',
                    'url': 'https://example.com/claude-updates',
                    'snippet': 'Claude shipped new enterprise features.',
                  },
                ],
              },
            },
          ),
        ],
        config: ChatConfig(systemPrompt: ''),
      );

      final toolResults = carriers
          .whereType<SyntheticCarrier>()
          .where((c) => c.role == SyntheticRole.toolResult)
          .toList();
      expect(toolResults, hasLength(1));
      expect(toolResults.single.toolCallId, 'call_web_1');
      expect(toolResults.single.content, contains('web_search query'));
      expect(toolResults.single.content, contains('Claude latest news 2026'));
      expect(
        toolResults.single.content,
        contains('https://example.com/claude-updates'),
      );
      expect(
        toolResults.single.content,
        contains('Claude shipped new enterprise features.'),
      );
      expect(toolResults.single.content, isNot(equals('已执行联网搜索')));

      await storage.deleteGroup(groupId);
    });

    test(
        'buildPlannerCarriers keeps current-turn chat-completions tool snapshot paired with tool result carrier',
        () async {
      final storage = DatabaseHelper(
        databaseName:
            'session_context_service_chat_completions_pairing_test.db',
      );
      final groupId = await storage.insertGroup(
        ChatGroup(
          title: 'chat completions pairing',
        ),
      );
      final turnRepository = ChatTurnRepository(storage);
      final eventRepository = ChatEventRepository(storage);
      final snapshotRepository = SessionContextSnapshotRepository(storage);

      final currentTurnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: '继续',
        ),
      );

      final service = SessionContextService(
        chatTurnRepository: turnRepository,
        chatEventRepository: eventRepository,
        snapshotRepository: snapshotRepository,
        chatStorage: storage,
        contextProjector: SessionContextProjector(),
        tokenBudgetService: _testTokenBudgetService(
          maxContextTokens: 10000,
          reservedOutputTokens: 1000,
          safetyMarginTokens: 500,
        ),
        summaryService: SessionSummaryService(
          summaryGenerator: (_) async => throw UnimplementedError(),
        ),
        chatService: ChatService(llm: _FakeBaseLlm()),
      );

      final carriers = await service.buildPlannerCarriers(
        groupId: groupId,
        currentTurnId: currentTurnId,
        currentTurnTranscript: [
          ChatEvent(
            turnId: currentTurnId,
            groupId: groupId,
            sequence: 1,
            eventType: ChatEventType.userMessage,
            role: MessageRole.user,
            content: '继续',
          ),
          ChatEvent(
            turnId: currentTurnId,
            groupId: groupId,
            sequence: 2,
            eventType: ChatEventType.assistantTurnSnapshot,
            role: MessageRole.assistant,
            payloadJson: const {
              'apiStyle': 'openaiChatCompletions',
              'rawAssistantMessage': {
                'role': 'assistant',
                'content': '',
                'tool_calls': [
                  {
                    'id': 'call_ask_1',
                    'type': 'function',
                    'function': {
                      'name': 'ask_user_question',
                      'arguments':
                          '{"questions":[{"id":"platform","question":"平台?"}]}',
                    },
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
            content: 'User answered AskUserQuestion:\n- 平台: Android',
            payloadJson: const {'providerCallId': 'call_ask_1'},
          ),
        ],
        config: ChatConfig(systemPrompt: ''),
      );

      final rawCarriers = carriers.whereType<RawAssistantCarrier>().toList();
      expect(rawCarriers, hasLength(1));
      expect(rawCarriers.single.apiStyle,
          ChatTurnProviderStyle.openaiChatCompletions);
      expect(
        (rawCarriers.single.rawJson['tool_calls'] as List).single['id'],
        'call_ask_1',
      );

      final toolResults = carriers
          .whereType<SyntheticCarrier>()
          .where((c) => c.role == SyntheticRole.toolResult)
          .toList();
      expect(toolResults, hasLength(1));
      expect(toolResults.single.toolCallId, 'call_ask_1');
      expect(toolResults.single.content, contains('平台: Android'));

      await storage.deleteGroup(groupId);
    });

    test(
        'buildPlannerCarriers keeps document text out of the image protocol for mixed input',
        () async {
      final storage = DatabaseHelper(
        databaseName: 'session_context_document_test.db',
      );
      final groupId = await storage.insertGroup(
        ChatGroup(
          title: 'attachment reminder carrier',
        ),
      );
      final turnRepository = ChatTurnRepository(storage);
      final eventRepository = ChatEventRepository(storage);
      final snapshotRepository = SessionContextSnapshotRepository(storage);

      final currentTurnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: '',
        ),
      );

      final service = SessionContextService(
        chatTurnRepository: turnRepository,
        chatEventRepository: eventRepository,
        snapshotRepository: snapshotRepository,
        chatStorage: storage,
        contextProjector: SessionContextProjector(),
        tokenBudgetService: _testTokenBudgetService(
          maxContextTokens: 10000,
          reservedOutputTokens: 1000,
          safetyMarginTokens: 500,
        ),
        summaryService: SessionSummaryService(
          summaryGenerator: (_) async => throw UnimplementedError(),
        ),
        chatService: ChatService(llm: _FakeBaseLlm()),
      );

      final carriers = await service.buildPlannerCarriers(
        groupId: groupId,
        currentTurnId: currentTurnId,
        currentTurnTranscript: [
          ChatEvent(
            turnId: currentTurnId,
            groupId: groupId,
            sequence: 1,
            eventType: ChatEventType.userMessage,
            role: MessageRole.user,
            content: '',
            payloadJson: {
              'attachments': [
                ChatAttachment(
                  localId: 'doc',
                  kind: ChatAttachmentKind.document,
                  source: ChatAttachmentSource.localFile,
                  fileName: 'notes.txt',
                  mimeType: 'text/plain',
                  status: ChatAttachmentStatus.ready,
                  providerFileRefJson: const {'text': 'Text from notes'},
                ).toJson(),
                ChatAttachment.image(
                  localId: 'att-1',
                  fileName: 'demo.png',
                  mimeType: 'image/png',
                  status: ChatAttachmentStatus.ready,
                  providerFileRefJson: const {
                    'data_url': 'data:image/png;base64,AAAA',
                  },
                ).toJson(),
              ],
            },
          ),
        ],
        config: ChatConfig(systemPrompt: ''),
      );

      final systemCarriers = carriers
          .whereType<SyntheticCarrier>()
          .where((c) => c.role == SyntheticRole.system)
          .toList();
      expect(
        systemCarriers.any(
          (carrier) =>
              carrier.content.contains('<system-reminder>') &&
              carrier.content.contains('The user sent 1 image attachment') &&
              carrier.content.contains('Do not say that no image was provided'),
        ),
        isTrue,
      );
      final attachmentUserCarriers = carriers
          .whereType<SyntheticCarrier>()
          .where((c) => c.role == SyntheticRole.user)
          .where((c) => c.attachments.isNotEmpty)
          .toList();
      expect(attachmentUserCarriers, hasLength(1));
      expect(
          attachmentUserCarriers.single.content, contains('Text from notes'));
      expect(attachmentUserCarriers.single.attachments.single.localId, 'att-1');

      await storage.deleteGroup(groupId);
    });

    test(
        'buildPlannerCarriers adds hidden attachment reminder for attachment-only user turn',
        () async {
      final storage = DatabaseHelper(
        databaseName: 'session_context_service_attachment_reminder_test.db',
      );
      final groupId = await storage.insertGroup(
        ChatGroup(
          title: 'attachment reminder carrier',
        ),
      );
      final turnRepository = ChatTurnRepository(storage);
      final eventRepository = ChatEventRepository(storage);
      final snapshotRepository = SessionContextSnapshotRepository(storage);

      final currentTurnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: '',
        ),
      );

      final service = SessionContextService(
        chatTurnRepository: turnRepository,
        chatEventRepository: eventRepository,
        snapshotRepository: snapshotRepository,
        chatStorage: storage,
        contextProjector: SessionContextProjector(),
        tokenBudgetService: _testTokenBudgetService(
          maxContextTokens: 10000,
          reservedOutputTokens: 1000,
          safetyMarginTokens: 500,
        ),
        summaryService: SessionSummaryService(
          summaryGenerator: (_) async => throw UnimplementedError(),
        ),
        chatService: ChatService(llm: _FakeBaseLlm()),
      );

      final carriers = await service.buildPlannerCarriers(
        groupId: groupId,
        currentTurnId: currentTurnId,
        currentTurnTranscript: [
          ChatEvent(
            turnId: currentTurnId,
            groupId: groupId,
            sequence: 1,
            eventType: ChatEventType.userMessage,
            role: MessageRole.user,
            content: '',
            payloadJson: {
              'attachments': [
                ChatAttachment.image(
                  localId: 'att-1',
                  fileName: 'demo.png',
                  mimeType: 'image/png',
                  status: ChatAttachmentStatus.ready,
                  providerFileRefJson: const {
                    'data_url': 'data:image/png;base64,AAAA',
                  },
                ).toJson(),
              ],
            },
          ),
        ],
        config: ChatConfig(systemPrompt: ''),
      );

      final systemCarriers = carriers
          .whereType<SyntheticCarrier>()
          .where((c) => c.role == SyntheticRole.system)
          .toList();
      expect(
        systemCarriers.any(
          (carrier) =>
              carrier.content.contains('<system-reminder>') &&
              carrier.content.contains('The user sent 1 image attachment') &&
              carrier.content.contains('Do not say that no image was provided'),
        ),
        isTrue,
      );
      final attachmentUserCarriers = carriers
          .whereType<SyntheticCarrier>()
          .where((c) => c.role == SyntheticRole.user)
          .where((c) => c.attachments.isNotEmpty)
          .toList();
      expect(attachmentUserCarriers, hasLength(1));
      expect(attachmentUserCarriers.single.attachments.single.localId, 'att-1');

      await storage.deleteGroup(groupId);
    });

    test(
        'buildPlannerCarriers does not use UI summary when tool payload is empty',
        () async {
      final storage = DatabaseHelper(
        databaseName: 'session_context_service_empty_tool_result_test.db',
      );
      final groupId = await storage.insertGroup(
        ChatGroup(
          title: 'empty tool result carrier',
        ),
      );
      final turnRepository = ChatTurnRepository(storage);
      final eventRepository = ChatEventRepository(storage);
      final snapshotRepository = SessionContextSnapshotRepository(storage);

      final currentTurnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: '搜索 Claude 最新新闻',
        ),
      );

      final service = SessionContextService(
        chatTurnRepository: turnRepository,
        chatEventRepository: eventRepository,
        snapshotRepository: snapshotRepository,
        chatStorage: storage,
        contextProjector: SessionContextProjector(),
        tokenBudgetService: _testTokenBudgetService(
          maxContextTokens: 10000,
          reservedOutputTokens: 1000,
          safetyMarginTokens: 500,
        ),
        summaryService: SessionSummaryService(
          summaryGenerator: (_) async => throw UnimplementedError(),
        ),
        chatService: ChatService(llm: _FakeBaseLlm()),
      );

      final carriers = await service.buildPlannerCarriers(
        groupId: groupId,
        currentTurnId: currentTurnId,
        currentTurnTranscript: [
          ChatEvent(
            turnId: currentTurnId,
            groupId: groupId,
            sequence: 1,
            eventType: ChatEventType.userMessage,
            role: MessageRole.user,
            content: '搜索 Claude 最新新闻',
          ),
          ChatEvent(
            turnId: currentTurnId,
            groupId: groupId,
            sequence: 2,
            eventType: ChatEventType.assistantTurnSnapshot,
            role: MessageRole.assistant,
            payloadJson: const {
              'apiStyle': 'anthropicMessages',
              'rawAssistantMessage': {
                'role': 'assistant',
                'content': [
                  {
                    'type': 'tool_use',
                    'id': 'call_web_empty',
                    'name': 'web_search',
                    'input': {'query': 'Claude latest news 2026'},
                  },
                ],
              },
            },
          ),
          ChatEvent(
            turnId: currentTurnId,
            groupId: groupId,
            sequence: 3,
            eventType: ChatEventType.toolResult,
            role: MessageRole.system,
            content: '已执行联网搜索',
            payloadJson: const {
              'toolName': 'web_search',
              'status': 'success',
              'summary': '已执行联网搜索',
              'providerCallId': 'call_web_empty',
              'data': {},
            },
          ),
        ],
        config: ChatConfig(systemPrompt: ''),
      );

      final toolResult = carriers
          .whereType<SyntheticCarrier>()
          .singleWhere((c) => c.role == SyntheticRole.toolResult);
      expect(toolResult.toolCallId, 'call_web_empty');
      expect(toolResult.content, isNot(equals('已执行联网搜索')));
      expect(toolResult.content, 'web_search completed with empty result.');

      await storage.deleteGroup(groupId);
    });

    test(
        'buildPlannerCarriers skips UI-only events (textDelta / reasoningDelta / '
        'assistantPlannerMessage) when no snapshot is present', () async {
      final storage = DatabaseHelper(
        databaseName: 'session_context_service_carriers_no_snapshot_test.db',
      );
      final groupId = await storage.insertGroup(
        ChatGroup(
          title: 'carriers-noraw',
        ),
      );
      final turnRepository = ChatTurnRepository(storage);
      final eventRepository = ChatEventRepository(storage);
      final snapshotRepository = SessionContextSnapshotRepository(storage);

      final pastTurnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.completed,
          userInput: 'q',
        ),
      );
      await eventRepository.appendUserMessage(
        turnId: pastTurnId,
        groupId: groupId,
        content: 'q',
      );
      // No assistantTurnSnapshot — only fragmented UI events.
      await eventRepository.appendAssistantPlannerMessage(
        turnId: pastTurnId,
        groupId: groupId,
        content: 'fragment only',
      );

      final currentTurnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: '继续',
        ),
      );

      final service = SessionContextService(
        chatTurnRepository: turnRepository,
        chatEventRepository: eventRepository,
        snapshotRepository: snapshotRepository,
        chatStorage: storage,
        contextProjector: SessionContextProjector(),
        tokenBudgetService: _testTokenBudgetService(
          maxContextTokens: 10000,
          reservedOutputTokens: 1000,
          safetyMarginTokens: 500,
        ),
        summaryService: SessionSummaryService(
          summaryGenerator: (_) async => throw UnimplementedError(),
        ),
        chatService: ChatService(llm: _FakeBaseLlm()),
      );

      final carriers = await service.buildPlannerCarriers(
        groupId: groupId,
        currentTurnId: currentTurnId,
        currentTurnTranscript: const [],
        config: ChatConfig(systemPrompt: 'sys'),
      );

      // No RawAssistantCarrier for that past turn (no snapshot was written).
      expect(carriers.whereType<RawAssistantCarrier>(), isEmpty);
      // But the user message still surfaces as a Synthetic user carrier.
      final userMessages = carriers
          .whereType<SyntheticCarrier>()
          .where((c) => c.role == SyntheticRole.user)
          .toList();
      expect(userMessages.any((c) => c.content == 'q'), isTrue);

      await storage.deleteGroup(groupId);
    });

    test(
        'buildPlannerCarriers keeps assistant snapshot but skips current-turn '
        'assistantPlannerMessage before toolResult continuation', () async {
      final storage = DatabaseHelper(
        databaseName:
            'session_context_service_skip_current_turn_planner_message_test.db',
      );
      final groupId = await storage.insertGroup(
        ChatGroup(title: 'carriers-current-turn-planner-message'),
      );
      final turnRepository = ChatTurnRepository(storage);
      final eventRepository = ChatEventRepository(storage);
      final snapshotRepository = SessionContextSnapshotRepository(storage);
      final currentTurnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: '可视化iOS架构',
        ),
      );

      final service = SessionContextService(
        chatTurnRepository: turnRepository,
        chatEventRepository: eventRepository,
        snapshotRepository: snapshotRepository,
        chatStorage: storage,
        contextProjector: SessionContextProjector(),
        tokenBudgetService: _testTokenBudgetService(
          maxContextTokens: 10000,
          reservedOutputTokens: 1000,
          safetyMarginTokens: 500,
        ),
        summaryService: SessionSummaryService(
          summaryGenerator: (_) async => throw UnimplementedError(),
        ),
        chatService: ChatService(llm: _FakeBaseLlm()),
      );

      final carriers = await service.buildPlannerCarriers(
        groupId: groupId,
        currentTurnId: currentTurnId,
        currentTurnTranscript: [
          ChatEvent(
            turnId: currentTurnId,
            groupId: groupId,
            sequence: 1,
            eventType: ChatEventType.userMessage,
            role: MessageRole.user,
            content: '可视化iOS架构',
          ),
          ChatEvent(
            turnId: currentTurnId,
            groupId: groupId,
            sequence: 2,
            eventType: ChatEventType.assistantTurnSnapshot,
            role: MessageRole.assistant,
            payloadJson: const {
              'apiStyle': 'anthropicMessages',
              'rawAssistantMessage': {
                'role': 'assistant',
                'content': [
                  {
                    'type': 'text',
                    'text':
                        'I\'ll create an interactive visualization of the iOS architecture. Let me first get the design contract.',
                  },
                  {
                    'type': 'tool_use',
                    'id': 'call_00_Wb4vfroJvsouMPg95VfJ6175',
                    'name': 'create_visualization__guideline',
                    'input': {},
                  },
                ],
              },
            },
          ),
          ChatEvent(
            turnId: currentTurnId,
            groupId: groupId,
            sequence: 3,
            eventType: ChatEventType.assistantPlannerMessage,
            role: MessageRole.assistant,
            content:
                'I\'ll create an interactive visualization of the iOS architecture. Let me first get the design contract.',
          ),
          ChatEvent(
            turnId: currentTurnId,
            groupId: groupId,
            sequence: 4,
            eventType: ChatEventType.toolResult,
            role: MessageRole.system,
            content:
                'create_visualization__guideline returned structured result',
            payloadJson: const {
              'toolName': 'create_visualization__guideline',
              'status': 'success',
              'summary':
                  'create_visualization__guideline returned structured result',
              'providerCallId': 'call_00_Wb4vfroJvsouMPg95VfJ6175',
              'data': {
                'usage': 'Use the host theme.',
                'host_markup_contract': '<div id="artifact-root"></div>',
                'layout_constraints': ['Leave vertical swipes to chat.'],
                'rendering_rules': ['Work offline.'],
              },
            },
          ),
        ],
        config: ChatConfig(systemPrompt: ''),
      );

      expect(carriers.whereType<RawAssistantCarrier>(), hasLength(1));
      final syntheticUsers = carriers
          .whereType<SyntheticCarrier>()
          .where((carrier) => carrier.role == SyntheticRole.user)
          .toList();
      expect(
        syntheticUsers.any((carrier) => carrier.content == '可视化iOS架构'),
        isTrue,
      );
      expect(
        syntheticUsers.any(
          (carrier) =>
              carrier.content ==
              'I\'ll create an interactive visualization of the iOS architecture. Let me first get the design contract.',
        ),
        isFalse,
      );

      final toolResults = carriers
          .whereType<SyntheticCarrier>()
          .where((carrier) => carrier.role == SyntheticRole.toolResult)
          .toList();
      expect(toolResults, hasLength(1));
      expect(
        toolResults.single.toolCallId,
        'call_00_Wb4vfroJvsouMPg95VfJ6175',
      );
      final content = toolResults.single.content;
      expect(content, contains('Use the host theme.'));
      expect(content, contains('artifact-root'));
      expect(content, contains('Leave vertical swipes to chat.'));
      expect(content, contains('Work offline.'));
      expect(content, isNot(contains('returned structured result')));

      await storage.deleteGroup(groupId);
    });

    test(
        'buildPlannerCarriers keeps interrupted partial assistant snapshot and reminder together',
        () async {
      final storage = DatabaseHelper(
        databaseName:
            'session_context_service_interrupted_partial_context_test.db',
      );
      final groupId = await storage.insertGroup(ChatGroup(title: 'partial'));
      final turnId = await storage.insertTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.cancelled,
          userInput: '继续刚才的回答',
          providerStyle: ChatTurnProviderStyle.openaiResponses,
        ),
      );
      final service = SessionContextService(
        chatTurnRepository: ChatTurnRepository(storage),
        chatEventRepository: ChatEventRepository(storage),
        snapshotRepository: SessionContextSnapshotRepository(storage),
        chatStorage: storage,
        contextProjector: SessionContextProjector(),
        tokenBudgetService: _testTokenBudgetService(
          maxContextTokens: 10000,
          reservedOutputTokens: 1000,
          safetyMarginTokens: 500,
        ),
        summaryService: SessionSummaryService(
          summaryGenerator: (_) async => throw UnimplementedError(),
        ),
        chatService: ChatService(llm: _FakeBaseLlm()),
      );

      final carriers = await service.buildPlannerCarriers(
        groupId: groupId,
        currentTurnId: turnId,
        currentTurnTranscript: [
          ChatEvent(
            turnId: turnId,
            groupId: groupId,
            sequence: 1,
            eventType: ChatEventType.userMessage,
            role: MessageRole.user,
            content: '继续刚才的回答',
            payloadJson: const {'userMessageKind': 'start'},
          ),
          ChatEvent(
            turnId: turnId,
            groupId: groupId,
            sequence: 2,
            eventType: ChatEventType.assistantTurnSnapshot,
            role: MessageRole.assistant,
            payloadJson: const {
              'apiStyle': 'openaiResponses',
              'rawAssistantMessage': {
                'interruptedPartialRecovery': true,
                'output': [
                  {
                    'type': 'message',
                    'role': 'assistant',
                    'content': [
                      {
                        'type': 'output_text',
                        'text': '这是半截回答',
                        'annotations': [],
                      },
                    ],
                  },
                ],
              },
            },
          ),
          ChatEvent(
            turnId: turnId,
            groupId: groupId,
            sequence: 3,
            eventType: ChatEventType.userMessage,
            role: MessageRole.user,
            content:
                'The previous response was interrupted before it completed.',
            payloadJson: const {'userMessageKind': 'systemReminder'},
          ),
        ],
        config: ChatConfig(systemPrompt: ''),
      );

      final userCarriers = carriers
          .whereType<SyntheticCarrier>()
          .where((carrier) => carrier.role == SyntheticRole.user)
          .toList(growable: false);
      expect(
        userCarriers.any((carrier) => carrier.content == '继续刚才的回答'),
        isTrue,
      );
      expect(carriers.whereType<RawAssistantCarrier>(), hasLength(1));
      expect(
        carriers.whereType<RawAssistantCarrier>().single.rawJson['output'],
        isNotEmpty,
      );
      expect(
        userCarriers.any(
          (carrier) =>
              carrier.content ==
              'The previous response was interrupted before it completed.',
        ),
        isTrue,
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

int _countOccurrences(String source, String needle) {
  if (needle.isEmpty) {
    return 0;
  }
  var start = 0;
  var count = 0;
  while (true) {
    final index = source.indexOf(needle, start);
    if (index < 0) {
      return count;
    }
    count += 1;
    start = index + needle.length;
  }
}

class _FakeBaseLlm implements BaseLLM {
  @override
  Map<String, dynamic> get config => const {};

  @override
  String getModelName(ChatConfig config) => 'gpt-5.4';

  @override
  Future<ModelTurnDecision?> planTurnDecision({
    required List<PlannerContextCarrier> carriers,
    required ChatTurnProviderStyle activeApiStyle,
    required bool currentTurnRunning,
    required ChatConfig config,
    required List<PlannerToolOption> availableTools,
    void Function(LlmRetryProgress progress)? onRetryScheduled,
  }) async {
    return null;
  }

  @override
  Future<String> processWebpageContent({
    required String webpageContent,
    required String prompt,
  }) async =>
      '';

  @override
  Future<String> summarizeConversation(List<ChatMessage> messages) async => '';
}
