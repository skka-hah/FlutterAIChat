import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/default_tool_runtime_registry.dart';
import 'package:flutter_test/flutter_test.dart';

import '../testing/testing.dart';

void main() {
  group('ToolExecutor.executeSearchChatHistory', () {
    test('当前分组存在匹配消息时返回稳定结果对象', () async {
      final executor = ToolExecutor(
        chatStorage: FakeChatStorage(
          initialMessagesByGroup: {
            1: [
              ChatMessage(
                id: 101,
                text: '数据库版本已经升级到 6',
                role: MessageRole.assistant,
                timestamp: DateTime(2026, 3, 27, 10, 0),
                status: MessageStatus.completed,
              ),
              ChatMessage(
                id: 102,
                text: '数据库 schema 已经补了 content_type 字段',
                role: MessageRole.user,
                timestamp: DateTime(2026, 3, 27, 9, 59),
                status: MessageStatus.completed,
              ),
              ChatMessage(
                id: 103,
                text: '这条消息和查询无关',
                role: MessageRole.user,
                timestamp: DateTime(2026, 3, 27, 9, 58),
                status: MessageStatus.completed,
              ),
            ],
          },
        ),
      );

      final result = await executor.executeSearchChatHistory(
        groupId: 1,
        queries: ['数据库'],
        maxResults: 2,
      );

      expect(result.status, ToolExecutionStatus.success);
      expect(result.summary, '已执行：搜索历史记录');
      expect(result.data['query'], '数据库');
      expect(result.data['matchCount'], 2);
      expect(result.data['matches'], hasLength(2));
      expect((result.data['matches'] as List).first['id'], 101);
      expect((result.data['matches'] as List).last['id'], 102);
    });

    test('查询为空时返回失败结果而不是抛异常', () async {
      final executor =
          ToolExecutor(chatStorage: FakeChatStorage());

      final result = await executor.executeSearchChatHistory(
        groupId: 1,
        queries: ['   '],
      );

      expect(result.status, ToolExecutionStatus.failure);
      expect(result.summary, contains('搜索失败'));
      expect(result.data['reason'], 'empty_query');
    });

    test('无匹配结果时返回成功且结果列表为空', () async {
      final executor = ToolExecutor(
        chatStorage: FakeChatStorage(
          initialMessagesByGroup: {
            1: [
              ChatMessage(
                id: 201,
                text: '这里只有结构化输出相关内容',
                role: MessageRole.assistant,
                timestamp: DateTime(2026, 3, 27, 8, 0),
                status: MessageStatus.completed,
              ),
            ],
          },
        ),
      );

      final result = await executor.executeSearchChatHistory(
        groupId: 1,
        queries: ['工具调用'],
      );

      expect(result.status, ToolExecutionStatus.success);
      expect(result.summary, '已执行：搜索历史记录');
      expect(result.data['matchCount'], 0);
      expect(result.data['matches'], isEmpty);
    });
  });

  group('ToolExecutor first-wave tool adapters', () {
    test('web_search returns structured success with stub adapter', () async {
      final executor = ToolExecutor(
        chatStorage: FakeChatStorage(),
        webSearcher: ({
          required query,
          maxResults,
          includeImages = false,
          options,
        }) async =>
            const ToolResult(
          toolName: 'web_search',
          status: ToolExecutionStatus.success,
          summary: '已执行联网搜索',
          data: {
            'query': 'OpenAI 最新消息',
            'provider': 'tavily',
            'results': [
              {
                'title': 'OpenAI launches new feature',
                'url': 'https://example.com/openai',
                'snippet': 'Latest OpenAI update.',
                'source': 'example.com',
              },
            ],
          },
        ),
      );

      final result = await executor.executeWebSearch(
        query: 'OpenAI 最新消息',
        maxResults: 3,
      );

      expect(result.status, ToolExecutionStatus.success);
      expect(result.summary, '已执行联网搜索');
      expect(result.data['provider'], 'tavily');
      expect((result.data['results'] as List).single['source'], 'example.com');
    });

    test('image search requests visuals and keeps text search independent',
        () async {
      final requests = <bool>[];
      final executor = ToolExecutor(
        chatStorage: FakeChatStorage(),
        webSearcher: ({
          required query,
          maxResults,
          includeImages = false,
          options,
        }) async {
          requests.add(includeImages);
          return const ToolResult(
            toolName: 'web_search',
            status: ToolExecutionStatus.success,
          );
        },
      );
      final registry = buildDefaultToolRuntimeRegistry(toolExecutor: executor);
      final now = DateTime(2026, 12, 26);
      for (final name in ['web_search', 'image_search']) {
        final handler = registry.findHandler(name)!;
        final args = await handler.normalizeArguments(
          rawArguments: {'query': '  木结构  '},
          userMessage: '比较一下木结构',
          history: const [],
          now: now,
        );
        expect(args.normalizedArguments['query'], '木结构');
        final result = await handler.execute(ToolExecutionContext(
          groupId: 1,
          toolName: name,
          arguments: args.normalizedArguments,
          history: const [],
          now: now,
        ));
        expect(result.toolName, name);
      }
      expect(requests, [false, true]);
    });

    test('fetch_webpage returns structured success with stub fetcher',
        () async {
      final executor = ToolExecutor(
        chatStorage: FakeChatStorage(),
        webpageFetcher: ({
          required groupId,
          required url,
          required prompt,
          sideRuntimeConfigOverride,
        }) async =>
            const ToolResult(
          toolName: 'fetch_webpage',
          status: ToolExecutionStatus.success,
          summary: '已读取网页',
          data: {
            'url': 'https://example.com',
            'title': 'Example',
            'content': '网页正文',
          },
        ),
      );

      final result = await executor.executeFetchWebpage(
        groupId: 1,
        url: 'https://example.com',
        prompt: '提取页面核心内容',
      );

      expect(result.status, ToolExecutionStatus.success);
      expect(result.summary, '已读取网页');
      expect(result.data['content'], '网页正文');
    });

    test('create_reminder returns failure when adapter is unavailable',
        () async {
      final executor = ToolExecutor(
        chatStorage: FakeChatStorage(),
      );

      final result = await executor.executeCreateReminder(
        title: '交周报',
      );

      expect(result.status, ToolExecutionStatus.failure);
      expect(result.errorMessage, 'unsupported_tool');
    });

    test('web_search returns failure when adapter is unavailable', () async {
      final executor = ToolExecutor(
        chatStorage: FakeChatStorage(),
      );

      final result = await executor.executeWebSearch(
        query: 'OpenAI 最新消息',
      );

      expect(result.status, ToolExecutionStatus.failure);
      expect(result.errorMessage, 'unsupported_tool');
    });

    test('create_calendar_event returns success with stub adapter', () async {
      final executor = ToolExecutor(
        chatStorage: FakeChatStorage(),
        calendarEventCreator: ({
          required title,
          required startAt,
          endAt,
          location,
          notes,
        }) async =>
            ToolResult(
          toolName: 'create_calendar_event',
          status: ToolExecutionStatus.success,
          summary: '已创建日历事件：$title',
          data: {
            'title': title,
            'startAt': startAt,
            'endAt': endAt,
            'location': location,
            'notes': notes,
          },
        ),
      );

      final result = await executor.executeCreateCalendarEvent(
        title: '项目评审',
        startAt: '2026-03-31T15:00:00+08:00',
      );

      expect(result.status, ToolExecutionStatus.success);
      expect(result.summary, contains('项目评审'));
    });

    test('share_result returns success with stub adapter', () async {
      final executor = ToolExecutor(
        chatStorage: FakeChatStorage(),
        resultSharer: ({required text, subject}) async => ToolResult(
          toolName: 'share_result',
          status: ToolExecutionStatus.success,
          summary: '已发起分享',
          data: {
            'text': text,
            'subject': subject,
          },
        ),
      );

      final result = await executor.executeShareResult(
        text: '这是一段要分享的内容',
        subject: '分享标题',
      );

      expect(result.status, ToolExecutionStatus.success);
      expect(result.summary, '已发起分享');
      expect(result.data['subject'], '分享标题');
    });
  });
}
