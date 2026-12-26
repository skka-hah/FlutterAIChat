import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/tool/tool_argument_property.dart';
import 'package:ai_chat/models/tool/tool_argument_schema.dart';
import 'package:ai_chat/models/tool/tool_definition.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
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
        ['web_search', 'create_reminder'],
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

    test('built-in handlers expose rich planner metadata', () {
      final definitions = [
        SearchChatHistoryToolHandler(searcher: _noopSearchHistory).definition,
        WebSearchToolHandler(webSearcher: _noopWebSearch).definition,
        FetchWebpageToolHandler(webpageFetcher: _noopFetchWebpage).definition,
        WriteToolHandler().definition,
        CreateReminderToolHandler(reminderCreator: _noopCreateReminder)
            .definition,
        CreateCalendarEventToolHandler(
          calendarEventCreator: _noopCreateCalendarEvent,
        ).definition,
        ShareResultToolHandler(resultSharer: _noopShareResult).definition,
      ];

      final webSearch =
          definitions.firstWhere((item) => item.name == 'web_search');
      final fetchWebpage =
          definitions.firstWhere((item) => item.name == 'fetch_webpage');
      final createReminder =
          definitions.firstWhere((item) => item.name == 'create_reminder');
      final shareResult =
          definitions.firstWhere((item) => item.name == 'share_result');

      expect(webSearch.descriptionForModel, contains('Sources:'));
      expect(webSearch.descriptionForModel, contains('You MUST use this year'));
      expect(
        webSearch.resolveDescriptionForModel(PromptLocale.chinese),
        contains('当前年份'),
      );
      expect(webSearch.argumentSchema?.required, contains('query'));

      expect(fetchWebpage.descriptionForModel, contains('URL'));
      expect(
        fetchWebpage.resolveDescriptionForModel(PromptLocale.chinese),
        contains('URL'),
      );
      expect(fetchWebpage.argumentSchema?.required, contains('url'));

      expect(createReminder.descriptionForModel, contains('reminder'));
      expect(
        createReminder.resolveDescriptionForModel(PromptLocale.chinese),
        contains('提醒'),
      );
      expect(createReminder.argumentSchema?.required,
          containsAll(['title', 'dueAt']));

      expect(shareResult.descriptionForModel, contains('share'));
      expect(
        shareResult.resolveDescriptionForModel(PromptLocale.chinese),
        contains('分享'),
      );
      expect(shareResult.argumentSchema?.required, contains('text'));
    });
  });
}

Future<ToolResult> _noopSearchHistory({
  required int groupId,
  required String query,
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
