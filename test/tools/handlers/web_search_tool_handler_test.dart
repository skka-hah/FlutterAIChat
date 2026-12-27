import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/handlers/web_search_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('WebSearchToolHandler', () {
    test('normalizes maxResults and executes search adapter', () async {
      final handler = WebSearchToolHandler(
        webSearcher: (
                {required query, maxResults, includeImages = false}) async =>
            ToolResult(
          toolName: 'web_search',
          status: ToolExecutionStatus.success,
          summary: '已执行联网搜索',
          data: {
            'query': query,
            'maxResults': maxResults,
            'includeImages': includeImages,
            'results': const [],
          },
        ),
      );

      final resolution = await handler.normalizeArguments(
        rawArguments: {'query': 'OpenAI 最新消息', 'includeImages': true},
        userMessage: '请搜索 OpenAI 最新消息',
        history: const [],
        now: DateTime(2026, 4, 12),
      );

      expect(resolution.isValid, isTrue);
      expect(resolution.normalizedArguments['query'], 'OpenAI 最新消息');
      final defaultLimit = resolution.normalizedArguments['maxResults'] as int;
      expect(defaultLimit, isPositive);
      expect(resolution.normalizedArguments, isNot(contains('includeImages')));

      final result = await handler.execute(
        ToolExecutionContext(
          groupId: 1,
          toolName: 'web_search',
          arguments: resolution.normalizedArguments,
          history: const <ChatMessage>[],
          now: DateTime(2026, 4, 12),
        ),
      );

      expect(result.status, ToolExecutionStatus.success);
      expect(result.data['query'], 'OpenAI 最新消息');
      expect(result.data['maxResults'], defaultLimit);
      expect(result.data['includeImages'], isFalse);
    });

    test('accepts planner num_results alias and clamps it into maxResults',
        () async {
      final handler = WebSearchToolHandler(
        webSearcher: (
                {required query, maxResults, includeImages = false}) async =>
            ToolResult(
          toolName: 'web_search',
          status: ToolExecutionStatus.success,
          summary: '已执行联网搜索',
          data: {
            'query': query,
            'maxResults': maxResults,
            'results': const [],
          },
        ),
      );

      Future<int> limit(String key, int given) async {
        final resolution = await handler.normalizeArguments(
          rawArguments: {'query': 'OpenAI latest news', key: given},
          userMessage: '搜索 OpenAI latest news',
          history: const [],
          now: DateTime(2026, 4, 13),
        );
        expect(resolution.isValid, isTrue);
        expect(resolution.normalizedArguments['query'], 'OpenAI latest news');
        return resolution.normalizedArguments['maxResults'] as int;
      }

      // Requests past the ceiling must converge, even if the policy changes.
      const excessive = 1000000;
      final ceiling = await limit('maxResults', excessive);
      expect(ceiling, inInclusiveRange(3, excessive - 1));
      for (final key in ['maxResults', 'num_results']) {
        expect(await limit(key, -1), 1);
        expect(await limit(key, 2), 2);
        expect(await limit(key, ceiling - 1), ceiling - 1);
        expect(await limit(key, ceiling + 1), ceiling);
        expect(await limit(key, excessive * 2), ceiling);
      }
    });

    test(
        'refreshes the reference month in both locales and keeps photo search separate',
        () {
      var reference = 'December 2026';
      final handler = WebSearchToolHandler(
        webSearcher: (
                {required query, maxResults, includeImages = false}) async =>
            throw UnimplementedError(),
        currentMonthYearProvider: () => reference,
      );

      final before = handler.definition;
      reference = 'January 2027';
      final after = handler.definition;
      for (final locale in PromptLocale.values) {
        final description = after.resolveDescriptionForModel(locale);
        expect(before.resolveDescriptionForModel(locale),
            contains('December 2026'));
        expect(description, contains(reference));
        expect(description, isNot(contains('December 2026')));
        final schema = after.toPlannerJsonSchema(locale: locale);
        expect(schema['properties'], isNot(contains('includeImages')));
        expect(schema['required'], ['query']);
        expect(schema['properties']['query']['type'], 'string');
        expect(schema['properties']['maxResults']['type'], 'integer');
      }
    });
  });
}
