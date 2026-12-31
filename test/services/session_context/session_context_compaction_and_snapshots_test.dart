import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/session/session_context_snapshot.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/repositories/session_context_snapshot_repository.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/session_context_projector.dart';
import 'package:ai_chat/services/session_context_service.dart';
import 'package:ai_chat/services/session_summary_service.dart';
import 'package:flutter_test/flutter_test.dart';

import 'session_context_test_support.dart';

void main() {
  setUpAll(initSessionContextTestDatabase);

  group('SessionContextService', () {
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
        tokenBudgetService: createTestTokenBudgetService(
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
        tokenBudgetService: createTestTokenBudgetService(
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
            content: '继续',
          ),
        ],
        config: ChatConfig(systemPrompt: '你是一个助手'),
      );

      final snapshot = await snapshotRepository.getLatestByGroup(groupId);
      expect(snapshot, isNotNull);
      expect(snapshot!.coveredUntilTurnId, historicalTurnId);
      expect(plannerMessages.first.text, contains('# currentDate'));
      final summaryMessage = plannerMessages.firstWhere(
        (message) => message.text.contains('已确认事实：需要按 token budget 自动压缩'),
      );
      expect(summaryMessage.role, MessageRole.user);
      expect(
        plannerMessages.map((message) => message.text).join('\n'),
        contains('最近历史：前一个 completed turn 应该保留原文'),
      );
      expect(plannerMessages.last.text, '继续');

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
        tokenBudgetService: createTestTokenBudgetService(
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
        chatService: ChatService(llm: FakeBaseLLM()),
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
        tokenBudgetService: createTestTokenBudgetService(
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

      expect(plannerMessages.first.text, contains('# currentDate'));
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
  });
}
