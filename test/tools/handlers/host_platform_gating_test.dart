import 'package:ai_chat/services/calendar/calendar_reader_service.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/tools/core/tool_runtime_registry.dart';
import 'package:ai_chat/tools/default_tool_runtime_registry.dart';
import 'package:ai_chat/tools/handlers/create_calendar_event_tool_handler.dart';
import 'package:ai_chat/tools/handlers/create_reminder_tool_handler.dart';
import 'package:ai_chat/tools/handlers/list_calendar_events_tool_handler.dart';
import 'package:ai_chat/tools/handlers/share_result_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../testing/testing.dart';

void main() {
  group('Host tool platform gating', () {
    const mobileOnlyTools = [
      'create_reminder',
      'create_calendar_event',
      'share_result',
      'list_calendar_events',
    ];

    test('mobile host tool handlers declare android and ios only', () {
      final reminderHandler = CreateReminderToolHandler(
        reminderCreator: ({required title, dueAt, note}) async =>
            const ToolResult(
          toolName: 'create_reminder',
          status: ToolExecutionStatus.success,
        ),
      );
      final calendarHandler = CreateCalendarEventToolHandler(
        calendarEventCreator: ({
          required title,
          required startAt,
          endAt,
          location,
          notes,
        }) async =>
            const ToolResult(
          toolName: 'create_calendar_event',
          status: ToolExecutionStatus.success,
        ),
      );
      final shareHandler = ShareResultToolHandler(
        resultSharer: ({required text, subject}) async => const ToolResult(
          toolName: 'share_result',
          status: ToolExecutionStatus.success,
        ),
      );
      final listCalendarHandler = ListCalendarEventsToolHandler(
        calendarEventsReader: ({
          required startAt,
          required endAt,
          query,
          limit = 20,
        }) async =>
            const CalendarReadOutcome(
          status: CalendarReadStatus.ok,
          events: [],
        ),
      );

      for (final handler in [
        reminderHandler,
        calendarHandler,
        shareHandler,
        listCalendarHandler,
      ]) {
        expect(
          handler.definition.supportedPlatforms,
          equals(const ['android', 'ios']),
          reason: handler.definition.name,
        );
      }

      final registry = ToolRuntimeRegistry(
        handlers: [
          reminderHandler,
          calendarHandler,
          shareHandler,
          listCalendarHandler,
        ],
      );

      for (final platform in const ['android', 'ios']) {
        expect(
          registry
              .getDefinitionsForPlatform(platform)
              .map((definition) => definition.name),
          unorderedEquals(mobileOnlyTools),
          reason: 'Expected all mobile host tools on $platform',
        );
      }

      for (final platform in const ['web', 'macos', 'windows', 'linux']) {
        expect(
          registry.getDefinitionsForPlatform(platform),
          isEmpty,
          reason: 'Expected no mobile host tools on $platform',
        );
      }
    });

    test('default tool registry hides mobile-only host tools on web and desktop',
        () {
      final registry = buildDefaultToolRuntimeRegistry(
        toolExecutor: ToolExecutor(chatStorage: FakeChatStorage()),
      );

      for (final platform in const ['android', 'ios']) {
        final names = registry
            .getDefinitionsForPlatform(platform)
            .map((definition) => definition.name)
            .toSet();
        expect(
          names,
          containsAll(const [
            'create_reminder',
            'create_calendar_event',
            'share_result',
          ]),
          reason: 'Missing mobile host tools on $platform',
        );
      }

      for (final platform in const ['web', 'macos', 'windows', 'linux']) {
        final names = registry
            .getDefinitionsForPlatform(platform)
            .map((definition) => definition.name)
            .toSet();
        for (final toolName in mobileOnlyTools) {
          expect(
            names,
            isNot(contains(toolName)),
            reason: '$toolName should not be exposed on $platform',
          );
        }
      }
    });
  });
}
