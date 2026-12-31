import 'dart:async';

import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/services/tool_executor.dart'
    show WebSearchOptions, WebSearchTimeRange, WebSearchTopic;
import 'package:ai_chat/tools/core/tool_argument_resolution.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/handlers/web_search_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('WebSearchToolHandler', () {
    Future<ToolArgumentResolution> normalize(
      WebSearchToolHandler handler,
      Map<String, dynamic> args,
    ) =>
        handler.normalizeArguments(
          rawArguments: args,
          userMessage: '',
          history: const [],
          now: DateTime(2026),
        );

    Future<ToolResult> run(
      WebSearchToolHandler handler,
      Map<String, dynamic> args,
    ) async {
      final normalized = await normalize(handler, args);
      expect(normalized.isValid, isTrue);
      return handler.execute(ToolExecutionContext(
        groupId: 1,
        toolName: 'web_search',
        arguments: normalized.normalizedArguments,
        history: const [],
        now: DateTime(2026),
      ));
    }

    ToolResult hits(List<String> urls) => ToolResult(
          toolName: 'web_search',
          status: ToolExecutionStatus.success,
          data: {
            'provider': 'test',
            'results': [
              for (final url in urls) {'url': url, 'title': url},
            ],
          },
        );

    test('accepts one or both query fields and validates search inputs',
        () async {
      final handler = WebSearchToolHandler(
        webSearcher: (
                {required query, maxResults, includeImages = false, options}) =>
            throw UnimplementedError(),
      );
      for (final invalid in <Map<String, dynamic>>[
        {},
        {'query': ' '},
        {'queries': []},
        {'queries': 'a'},
        {
          'queries': ['a', ' ']
        },
        {
          'queries': ['a', 1]
        },
        {'queries': List.filled(5, 'same')},
        {'query': 'a', 'extendedResearch': 'true'},
        {
          'queries': ['a'],
          'extendedResearch': null
        },
      ]) {
        expect((await normalize(handler, invalid)).isValid, isFalse,
            reason: invalid.toString());
      }
      final basic =
          await normalize(handler, {'query': ' a ', 'extendedResearch': false});
      expect(basic.normalizedArguments, {'query': 'a', 'maxResults': 5});
      final extended = await normalize(handler, {
        'queries': [' a ', 'A', 'a'],
        'extendedResearch': true,
      });
      expect(extended.normalizedArguments, {
        'queries': ['a', 'A'],
        'maxResults': 5,
        'extendedResearch': true,
      });
      final combined = await normalize(handler, {
        'query': ' alpha ',
        'queries': ['beta', 'alpha'],
      });
      expect(combined.normalizedArguments, {
        'queries': ['alpha', 'beta'],
        'maxResults': 5,
      });
      expect(
          (await normalize(handler, {
            'queries': ['beta']
          }))
              .isValid,
          isTrue);
      expect((await normalize(handler, {'query': 'alpha'})).isValid, isTrue);
      final scalarWithEmptyBatch = await normalize(handler, {
        'query': 'alpha',
        'queries': [],
      });
      expect(scalarWithEmptyBatch.isValid, isTrue);
      expect(scalarWithEmptyBatch.normalizedArguments, {
        'query': 'alpha',
        'maxResults': 5,
      });
      expect(
          (await normalize(handler, {
            'query': null,
            'queries': ['beta'],
          }))
              .isValid,
          isTrue);
      expect(
          (await normalize(handler, {
            'query': 'alpha',
            'queries': null,
          }))
              .isValid,
          isTrue);
      expect(
          (await normalize(handler, {
            'query': 'alpha',
            'queries': ['beta', 'gamma', 'delta', 'epsilon'],
          }))
              .isValid,
          isFalse);
    });

    test('parallel unique queries interleave ranked hits under one shared cap',
        () async {
      final pending = <String, Completer<ToolResult>>{};
      final handler = WebSearchToolHandler(
        webSearcher: (
            {required query, maxResults, includeImages = false, options}) {
          expect(includeImages, isFalse);
          expect(maxResults, 3);
          expect(pending, isNot(contains(query)));
          return (pending[query] = Completer<ToolResult>()).future;
        },
      );
      final result = run(handler, {
        'queries': ['alpha', 'alpha ', 'beta'],
        'maxResults': 3,
      });
      await Future<void>.delayed(Duration.zero);
      expect(pending.keys, ['alpha', 'beta']);
      pending['beta']!.complete(hits(['b', 'a', 'c']));
      pending['alpha']!.complete(hits(['a', 'c', 'a']));
      final response = await result;
      expect(response.status, ToolExecutionStatus.success);
      final sources = response.data['results'] as List;
      expect(sources.map((item) => item['url']), ['a', 'b', 'c']);
      expect(sources.map((item) => item['queryIndices']), [
        [0, 1],
        [1],
        [0, 1],
      ]);
      expect(response.data['queryOutcomes'], [
        for (final query in ['alpha', 'beta'])
          {
            'query': query,
            'status': 'success',
            'resultCount': 3,
            'provider': 'test'
          }
      ]);
    });

    test('preserves partial evidence, empty responses and independent errors',
        () async {
      final handler = WebSearchToolHandler(
        webSearcher: ({
          required query,
          maxResults,
          includeImages = false,
          options,
        }) async =>
            switch (query) {
          'timeout' => throw TimeoutException('sensitive details'),
          'invalid' => const ToolResult(
              toolName: 'web_search',
              status: ToolExecutionStatus.success,
              data: {
                'results': [{}]
              },
            ),
          'error' => const ToolResult(
              toolName: 'web_search',
              status: ToolExecutionStatus.failure,
              errorMessage: 'http_503',
              data: {
                'results': [
                  {'url': 'not evidence'}
                ]
              },
            ),
          'empty' => hits([]),
          _ => hits(['result']),
        },
      );
      final mixed = await run(handler, {
        'queries': ['error', 'success', 'empty', 'timeout'],
      });
      expect(mixed.status, ToolExecutionStatus.success);
      expect(mixed.data['queryOutcomes'], [
        {'query': 'error', 'status': 'failure', 'reason': 'http_503'},
        {
          'query': 'success',
          'status': 'success',
          'provider': 'test',
          'resultCount': 1
        },
        {
          'query': 'empty',
          'status': 'success',
          'provider': 'test',
          'resultCount': 0
        },
        {'query': 'timeout', 'status': 'failure', 'reason': 'search_timeout'},
      ]);
      expect(mixed.data['results'], [
        {
          'url': 'result',
          'title': 'result',
          'queryIndices': [1]
        },
      ]);
      final empty = await run(handler, {
        'queries': ['empty', 'error']
      });
      expect(empty.status, ToolExecutionStatus.success);
      expect(empty.data['results'], isEmpty);
      final failed = await run(handler, {
        'queries': ['error', 'timeout']
      });
      expect(failed.status, ToolExecutionStatus.failure);
      expect(failed.errorMessage, 'search_failed');
      expect(failed.data, isNot(contains('results')));
      expect(failed.data['queryOutcomes'], hasLength(2));
      final invalid = await run(handler, {
        'queries': ['invalid']
      });
      expect(invalid.status, ToolExecutionStatus.failure);
      expect(invalid.errorMessage, 'invalid_response');
      expect(invalid.data, isNot(contains('results')));
    });

    test('parallel batches share slots without stalling a single search',
        () async {
      final gate = Completer<void>();
      final started = <String>[];
      final handler = WebSearchToolHandler(
        webSearcher: ({
          required query,
          maxResults,
          includeImages = false,
          options,
        }) async {
          started.add(query);
          if (query != 'single') await gate.future;
          return hits([query]);
        },
      );
      final first = run(handler, {
        'queries': ['a', 'b', 'c', 'd']
      });
      final second = run(handler, {
        'queries': ['x', 'y']
      });
      final single = await run(handler, {'query': 'single'});
      expect(single.status, ToolExecutionStatus.success);
      expect(started, ['a', 'b', 'c', 'd', 'single']);
      gate.complete();
      await Future.wait([first, second]);
      expect(started, containsAll(['x', 'y']));
    });

    test('normalizes maxResults and executes search adapter', () async {
      final handler = WebSearchToolHandler(
        webSearcher: ({
          required query,
          maxResults,
          includeImages = false,
          options,
        }) async =>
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
        webSearcher: ({
          required query,
          maxResults,
          includeImages = false,
          options,
        }) async =>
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
        webSearcher: ({
          required query,
          maxResults,
          includeImages = false,
          options,
        }) async =>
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
        expect(schema['required'], isEmpty);
        expect(schema['properties']['query']['type'], 'string');
        expect(schema['properties']['queries']['items']['type'], 'string');
        expect(schema['properties']['extendedResearch']['type'], 'boolean');
        expect(schema['properties']['maxResults']['type'], 'integer');
        expect(schema['properties']['topic']['enum'],
            ['general', 'news', 'academic', 'code']);
        expect(schema['properties']['timeRange']['enum'],
            ['day', 'week', 'month', 'year']);
      }
    });

    test('validates and forwards topic, timeRange and domain filters',
        () async {
      WebSearchOptions? captured;
      final handler = WebSearchToolHandler(
        webSearcher: ({
          required query,
          maxResults,
          includeImages = false,
          options,
        }) async {
          captured = options;
          return hits(['https://docs.flutter.dev/release']);
        },
      );

      for (final invalid in <Map<String, dynamic>>[
        {'query': 'a', 'topic': 'finance'},
        {'query': 'a', 'timeRange': 'decade'},
        {'query': 'a', 'includeDomains': 'flutter.dev'},
        {
          'query': 'a',
          'includeDomains': ['localhost']
        },
        {
          'query': 'a',
          'excludeDomains': List.filled(6, 'example.com')
        },
      ]) {
        expect((await normalize(handler, invalid)).isValid, isFalse,
            reason: invalid.toString());
      }

      final result = await run(handler, {
        'query': 'Flutter Impeller',
        'topic': 'code',
        'timeRange': 'month',
        'includeDomains': ['https://docs.flutter.dev/ui', 'dart.dev'],
        'excludeDomains': ['example.com'],
      });
      expect(result.status, ToolExecutionStatus.success);
      expect(captured?.topic, WebSearchTopic.code);
      expect(captured?.timeRange, WebSearchTimeRange.month);
      expect(captured?.includeDomains, ['docs.flutter.dev', 'dart.dev']);
      expect(captured?.excludeDomains, ['example.com']);
    });
  });
}
