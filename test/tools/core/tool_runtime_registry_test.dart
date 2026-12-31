import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/tool/tool_argument_property.dart';
import 'package:ai_chat/models/tool/tool_argument_schema.dart';
import 'package:ai_chat/models/tool/tool_definition.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/tool_executor.dart' show WebSearchOptions;
import 'package:ai_chat/tools/handlers/create_calendar_event_tool_handler.dart';
import 'package:ai_chat/tools/handlers/create_reminder_tool_handler.dart';
import 'package:ai_chat/tools/handlers/fetch_webpage_tool_handler.dart';
import 'package:ai_chat/tools/handlers/search_chat_history_tool_handler.dart';
import 'package:ai_chat/tools/handlers/share_result_tool_handler.dart';
import 'package:ai_chat/tools/handlers/web_search_tool_handler.dart';
import 'package:ai_chat/tools/handlers/write_tool_handler.dart';
import 'package:ai_chat/tools/core/tool_argument_resolution.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/core/tool_handler.dart';
import 'package:ai_chat/tools/core/tool_runtime_registry.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ToolRuntimeRegistry', () {
    test('returns registered handler by tool name', () {
      final registry = ToolRuntimeRegistry(
        handlers: [
          _FakeToolHandler(toolName: 'web_search'),
        ],
      );

      expect(registry.findHandler('web_search'), isNotNull);
      expect(registry.findHandler('missing_tool'), isNull);
    });

    test(
        'does not resolve unknown tool names that are not explicitly registered',
        () {
      final registry = ToolRuntimeRegistry(
        handlers: [
          _FakeToolHandler(toolName: 'web_search'),
        ],
      );

      expect(registry.findHandler('search_news'), isNull);
    });

    test('exposes all tool definitions for decision service', () {
      final registry = ToolRuntimeRegistry(
        handlers: [
          _FakeToolHandler(toolName: 'web_search'),
          _FakeToolHandler(toolName: 'create_reminder'),
        ],
      );

      expect(
        registry.getAllDefinitions().map((item) => item.name).toList(),
        unorderedEquals(['web_search', 'create_reminder']),
      );
    });

    test('filters tool definitions by supported platform', () {
      final registry = ToolRuntimeRegistry(
        handlers: [
          _FakeToolHandler(
            toolName: 'web_search',
            supportedPlatforms: const ['web', 'ios'],
          ),
          _FakeToolHandler(
            toolName: 'create_reminder',
            supportedPlatforms: const ['ios'],
          ),
        ],
      );

      expect(
        registry
            .getDefinitionsForPlatform('web')
            .map((item) => item.name)
            .toList(),
        ['web_search'],
      );
    });

    test('built-in schemas expose localized fields accepted by their handlers',
        () async {
      final registry = ToolRuntimeRegistry(handlers: [
        WebSearchToolHandler(webSearcher: _noopWebSearch),
        FetchWebpageToolHandler(webpageFetcher: _noopFetchWebpage),
        WriteToolHandler(),
        CreateReminderToolHandler(reminderCreator: _noopCreateReminder),
        CreateCalendarEventToolHandler(
            calendarEventCreator: _noopCreateCalendarEvent),
        ShareResultToolHandler(resultSharer: _noopShareResult),
      ]);

      const samples = {
        'web_search': {'query': 'program notes'},
        'fetch_webpage': {'url': 'https://example.org'},
        'Write': {'file_path': 'dates.txt', 'content': 'Tuesday'},
        'create_reminder': {'title': 'Call', 'dueAt': '2027-05-04T09:00:00'},
        'create_calendar_event': {
          'title': 'Show',
          'startAt': '2027-05-04T19:30:00'
        },
        'share_result': {'text': 'Tuesday 7:30 PM'},
      };
      for (final entry in samples.entries) {
        final handler = registry.findHandler(entry.key)!;
        final definition = handler.definition;
        final en = definition.toPlannerJsonSchema();
        final zh = definition.toPlannerJsonSchema(locale: PromptLocale.chinese);
        expect(definition.argumentSchema, isNotNull);
        expect(definition.resolveDescriptionForModel(PromptLocale.english),
            definition.descriptionForModel);
        expect(definition.resolveDescriptionForModel(PromptLocale.chinese),
            isNot(definition.descriptionForModel));
        for (final schema in [en, zh]) {
          // web_search accepts either one query or an independent query list.
          final required =
              entry.key == 'web_search' ? const <String>[] : entry.value.keys;
          expect(schema['required'], unorderedEquals(required),
              reason: entry.key);
          if (entry.key == 'web_search') {
            expect(schema['properties']['queries']['type'], 'array');
            expect(schema['properties']['queries']['maxItems'], 4);
            expect(schema['properties']['query'], isNot(contains('maxItems')));
            expect(schema['properties']['queries']['items']['type'], 'string');
          }
          for (final field in entry.value.keys) {
            expect(schema['properties'][field]['type'], 'string',
                reason: '${entry.key}.$field');
          }
        }

        Future<ToolArgumentResolution> normalize(Map<String, dynamic> args) =>
            handler.normalizeArguments(
                rawArguments: args,
                userMessage: '',
                history: const [],
                now: DateTime(2026));
        expect((await normalize(entry.value)).isValid, isTrue,
            reason: entry.key);
        if (entry.key == 'web_search') {
          expect(
              (await normalize({
                'queries': ['store', 'museum']
              }))
                  .isValid,
              isTrue);
        }
        for (final field in entry.value.keys) {
          final localized = definition
              .argumentSchema!.properties[field]!.localizedDescription!;
          expect(en['properties'][field]['description'], localized.english);
          expect(zh['properties'][field]['description'], localized.chinese);
          final missing = await normalize({...entry.value}..remove(field));
          expect(missing.isValid, isFalse,
              reason: '${entry.key} requires $field');
        }
      }
    });

    test('history lookup accepts either a range or a query in both locales',
        () async {
      final handler =
          SearchChatHistoryToolHandler(searcher: _noopSearchHistory);
      for (final locale in PromptLocale.values) {
        final schema = handler.definition.toPlannerJsonSchema(locale: locale);
        expect(schema['required'], isEmpty);
        expect(schema['properties']['query']['type'], 'string');
        expect(schema['properties']['maxResults']['type'], 'integer');
        expect(schema['properties']['range']['enum'], contains('earliest'));
        final batch = schema['properties']['queries'];
        expect(batch['type'], 'array');
        expect(batch['maxItems'], 4);
        expect(batch['items']['type'], 'string');
      }

      Future<ToolArgumentResolution> normalize(Map<String, dynamic> args) =>
          handler.normalizeArguments(
            rawArguments: args,
            userMessage: '',
            history: const [],
            now: DateTime(2026),
          );
      for (final query in ['venue', '收据编号']) {
        final result =
            await normalize({'query': '  $query  ', 'maxResults': 2});
        expect(result.isValid, isTrue);
        expect(result.normalizedArguments['query'], query);
        expect(result.normalizedArguments['maxResults'], 2);
      }
      for (final args in <Map<String, dynamic>>[
        {},
        {'query': '   '},
        {'query': 42},
      ]) {
        final result = await normalize(args);
        expect(result.isValid, isFalse);
        expect(result.errorCode, 'invalid_query');
      }
      for (final (args, valid) in const [
        (
          {
            'queries': ['one', 'two']
          },
          true
        ),
        (
          {
            'queries': ['one'],
            'query': 'two'
          },
          true
        ),
        (
          {
            'queries': ['one'],
            'range': 'earliest'
          },
          false
        ),
        (
          {
            'queries': ['one'],
            'beforeTurnId': 3
          },
          false
        ),
        ({'queries': []}, false),
        (
          {
            'queries': ['one', '   ']
          },
          false
        ),
        (
          {
            'queries': ['one', 2]
          },
          false
        ),
        (
          {
            'queries': ['a', 'b', 'c', 'd', 'e']
          },
          false
        ),
        ({'range': 'earliest'}, true),
        ({'range': 'earlier', 'beforeTurnId': 2}, true),
        ({'query': 'venue', 'range': 'earliest'}, false),
        ({'range': 'earlier'}, false),
      ]) {
        final resolution = await normalize(args);
        expect(resolution.isValid, valid, reason: args.toString());
      }
    });
  });
}

Future<ToolResult> _noopSearchHistory({
  required int groupId,
  required List<String> queries,
  required int maxResults,
  int? beforeMessageId,
}) async {
  return const ToolResult(
    toolName: 'search_chat_history',
    status: ToolExecutionStatus.success,
    summary: 'ok',
  );
}

Future<ToolResult> _noopWebSearch({
  required String query,
  int? maxResults,
  bool includeImages = false,
  WebSearchOptions? options,
}) async {
  return const ToolResult(
    toolName: 'web_search',
    status: ToolExecutionStatus.success,
    summary: 'ok',
  );
}

Future<ToolResult> _noopFetchWebpage({
  required int groupId,
  required String url,
  required String prompt,
  dynamic sideRuntimeConfigOverride,
}) async {
  return const ToolResult(
    toolName: 'fetch_webpage',
    status: ToolExecutionStatus.success,
    summary: 'ok',
  );
}

Future<ToolResult> _noopCreateReminder({
  required String title,
  String? dueAt,
  String? note,
}) async {
  return const ToolResult(
    toolName: 'create_reminder',
    status: ToolExecutionStatus.success,
    summary: 'ok',
  );
}

Future<ToolResult> _noopCreateCalendarEvent({
  required String title,
  required String startAt,
  String? endAt,
  String? location,
  String? notes,
}) async {
  return const ToolResult(
    toolName: 'create_calendar_event',
    status: ToolExecutionStatus.success,
    summary: 'ok',
  );
}

Future<ToolResult> _noopShareResult({
  required String text,
  String? subject,
}) async {
  return const ToolResult(
    toolName: 'share_result',
    status: ToolExecutionStatus.success,
    summary: 'ok',
  );
}

class _FakeToolHandler extends ToolHandler {
  _FakeToolHandler({
    required this.toolName,
    this.supportedPlatforms = const ['android', 'ios', 'web'],
  });

  final String toolName;
  final List<String> supportedPlatforms;

  @override
  ToolDefinition get definition => ToolDefinition(
        name: toolName,
        descriptionForModel: '$toolName planner description',
        argumentSchema: const ToolArgumentSchema(
          properties: {
            'query': ToolArgumentProperty.string(
              description: 'query description',
            ),
          },
          required: ['query'],
        ),
        supportedPlatforms: supportedPlatforms,
      );

  @override
  Future<ToolResult> execute(ToolExecutionContext context) async {
    return ToolResult(
      toolName: toolName,
      status: ToolExecutionStatus.success,
      summary: 'ok',
    );
  }

  @override
  Future<ToolArgumentResolution> normalizeArguments({
    required Map<String, dynamic> rawArguments,
    required String userMessage,
    required List<ChatMessage> history,
    required DateTime now,
  }) async {
    return ToolArgumentResolution.valid(rawArguments);
  }
}
