import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/calendar/calendar_reader_service.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/tools/handlers/list_calendar_events_tool_handler.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final anchor = DateTime(2026, 4, 20, 14, 30);

  ListCalendarEventsToolHandler buildHandler({
    CalendarEventsReader? reader,
    DateTime Function()? nowProvider,
  }) {
    return ListCalendarEventsToolHandler(
      calendarEventsReader: reader ??
          ({
            required startAt,
            required endAt,
            query,
            limit = 20,
          }) async =>
              const CalendarReadOutcome(status: CalendarReadStatus.ok),
      nowProvider: nowProvider,
    );
  }

  group('ListCalendarEventsToolHandler definition', () {
    test('exposes read-only mobile calendar metadata', () {
      final def = buildHandler().definition;
      expect(def.name, 'list_calendar_events');
      expect(def.supportedPlatforms, ['android', 'ios']);
      expect(def.isConcurrencySafe, isTrue);
      expect(def.requiresConfirmation, isFalse);
      expect(def.resolveTitle(PromptLocale.english), 'Read Calendar Events');
      expect(def.resolveTitle(PromptLocale.chinese), '查看日历日程');
      expect(
        def.resolveDescriptionForModel(PromptLocale.english),
        contains('read-only'),
      );
      expect(
        def.resolveDescriptionForModel(PromptLocale.chinese),
        contains('只读'),
      );
    });
  });

  group('ListCalendarEventsToolHandler.normalizeArguments', () {
    test('defaults omitted range to today 00:00 through +7 days and limit 20',
        () async {
      final handler = buildHandler();
      final resolution = await handler.normalizeArguments(
        rawArguments: const {},
        userMessage: '我这周有什么日程？',
        history: const [],
        now: anchor,
      );

      expect(resolution.isValid, isTrue);
      expect(
        DateTime.parse(resolution.normalizedArguments['startAt'] as String),
        DateTime(2026, 4, 20, 0, 0, 0),
      );
      expect(
        DateTime.parse(resolution.normalizedArguments['endAt'] as String),
        DateTime(2026, 4, 27, 0, 0, 0),
      );
      expect(resolution.normalizedArguments['limit'], 20);
      expect(resolution.normalizedArguments.containsKey('query'), isFalse);
    });

    test('normalizes YYYY-MM-DD date-only strings to local start/end of day',
        () async {
      final handler = buildHandler();
      final resolution = await handler.normalizeArguments(
        rawArguments: const {
          'startAt': '2026-04-20',
          'endAt': '2026-04-20',
          'query': '  项目评审  ',
          'limit': 80,
        },
        userMessage: '今天有什么项目评审？',
        history: const [],
        now: anchor,
      );

      expect(resolution.isValid, isTrue);
      expect(
        DateTime.parse(resolution.normalizedArguments['startAt'] as String),
        DateTime(2026, 4, 20, 0, 0, 0),
      );
      expect(
        DateTime.parse(resolution.normalizedArguments['endAt'] as String),
        DateTime(2026, 4, 20, 23, 59, 59, 999),
      );
      expect(resolution.normalizedArguments['query'], '项目评审');
      expect(resolution.normalizedArguments['limit'], 50);
    });

    test('normalizes relative day keywords against anchor date', () async {
      final handler = buildHandler();
      final resolution = await handler.normalizeArguments(
        rawArguments: const {
          'startAt': 'tomorrow',
          'endAt': '明天',
        },
        userMessage: '明天有什么安排',
        history: const [],
        now: anchor,
      );

      expect(resolution.isValid, isTrue);
      expect(
        DateTime.parse(resolution.normalizedArguments['startAt'] as String),
        DateTime(2026, 4, 21, 0, 0, 0),
      );
      expect(
        DateTime.parse(resolution.normalizedArguments['endAt'] as String),
        DateTime(2026, 4, 21, 23, 59, 59, 999),
      );
    });

    test('rejects query ranges longer than 90 days', () async {
      final handler = buildHandler();
      final resolution = await handler.normalizeArguments(
        rawArguments: const {
          'startAt': '2026-04-01',
          'endAt': '2026-07-05',
        },
        userMessage: '查一下接下来三个多月的日程',
        history: const [],
        now: anchor,
      );

      expect(resolution.isValid, isFalse);
      expect(resolution.errorCode, 'range_too_large');
    });

    test('rejects invalid dates, reversed ranges, and invalid limits',
        () async {
      final handler = buildHandler();

      final invalidCalendarDate = await handler.normalizeArguments(
        rawArguments: const {'startAt': '2026-02-30'},
        userMessage: '',
        history: const [],
        now: anchor,
      );
      expect(invalidCalendarDate.isValid, isFalse);
      expect(invalidCalendarDate.errorCode, 'invalid_start_at');

      final reversed = await handler.normalizeArguments(
        rawArguments: const {
          'startAt': '2026-04-25T10:00:00',
          'endAt': '2026-04-24T10:00:00',
        },
        userMessage: '',
        history: const [],
        now: anchor,
      );
      expect(reversed.isValid, isFalse);
      expect(reversed.errorCode, 'invalid_date_range');

      final zeroLimit = await handler.normalizeArguments(
        rawArguments: const {'limit': 0},
        userMessage: '',
        history: const [],
        now: anchor,
      );
      expect(zeroLimit.isValid, isFalse);
      expect(zeroLimit.errorCode, 'invalid_limit');
    });
  });

  group('ListCalendarEventsToolHandler.execute', () {
    test('returns structured ok payload and forwards query/limit to reader',
        () async {
      DateTime? capturedStart;
      DateTime? capturedEnd;
      String? capturedQuery;
      int? capturedLimit;

      final handler = buildHandler(
        reader: ({
          required startAt,
          required endAt,
          query,
          limit = 20,
        }) async {
          capturedStart = startAt;
          capturedEnd = endAt;
          capturedQuery = query;
          capturedLimit = limit;
          return const CalendarReadOutcome(
            status: CalendarReadStatus.ok,
            truncated: true,
            events: [
              CalendarEventSummary(
                id: '42_1',
                title: '设计评审',
                startAt: '2026-04-20T15:00:00+08:00',
                endAt: '2026-04-20T16:00:00+08:00',
                location: 'B座 201',
                calendarName: '工作',
              ),
            ],
          );
        },
      );

      final resolution = await handler.normalizeArguments(
        rawArguments: const {
          'startAt': '2026-04-20',
          'endAt': '2026-04-20',
          'query': '评审',
          'limit': 10,
        },
        userMessage: '今天有哪些评审会',
        history: const [],
        now: anchor,
      );

      final result = await handler.execute(
        ToolExecutionContext(
          groupId: 1,
          toolName: ListCalendarEventsToolHandler.toolName,
          arguments: resolution.normalizedArguments,
          history: const [],
          now: anchor,
        ),
      );

      expect(capturedStart, DateTime(2026, 4, 20, 0, 0, 0));
      expect(capturedEnd, DateTime(2026, 4, 20, 23, 59, 59, 999));
      expect(capturedQuery, '评审');
      expect(capturedLimit, 10);

      expect(result.status, ToolExecutionStatus.success);
      expect(result.data['status'], 'ok');
      expect(result.data['permissionStatus'], 'granted');
      expect(result.data['query'], '评审');
      expect(result.data['count'], 1);
      expect(result.data['truncated'], isTrue);
      expect(result.data['events'], [
        {
          'id': '42_1',
          'title': '设计评审',
          'startAt': '2026-04-20T15:00:00+08:00',
          'endAt': '2026-04-20T16:00:00+08:00',
          'allDay': false,
          'location': 'B座 201',
          'calendarName': '工作',
        },
      ]);
    });

    test('returns actionable failure receipt when permission is denied',
        () async {
      final handler = buildHandler(
        reader: ({
          required startAt,
          required endAt,
          query,
          limit = 20,
        }) async =>
            const CalendarReadOutcome(
          status: CalendarReadStatus.permissionDenied,
        ),
      );

      final result = await handler.execute(
        ToolExecutionContext(
          groupId: 1,
          toolName: ListCalendarEventsToolHandler.toolName,
          arguments: {
            'startAt': DateTime(2026, 4, 20).toIso8601String(),
            'endAt': DateTime(2026, 4, 27).toIso8601String(),
            'limit': 20,
          },
          history: const [],
          now: anchor,
        ),
      );

      expect(result.status, ToolExecutionStatus.failure);
      expect(result.errorMessage, 'permission_denied');
      expect(result.data['status'], 'permission_denied');
      expect(result.data['permissionStatus'], 'permission_denied');
      expect(result.data['events'], isEmpty);
      expect(result.data['message'], isA<String>());
      expect(result.summary, contains('权限'));
    });

    test('returns clean unsupported failure when platform has no bridge',
        () async {
      final handler = buildHandler(
        reader: ({
          required startAt,
          required endAt,
          query,
          limit = 20,
        }) async =>
            const CalendarReadOutcome(
          status: CalendarReadStatus.unsupported,
        ),
      );

      final result = await handler.execute(
        ToolExecutionContext(
          groupId: 1,
          toolName: ListCalendarEventsToolHandler.toolName,
          arguments: {
            'startAt': DateTime(2026, 4, 20).toIso8601String(),
            'endAt': DateTime(2026, 4, 27).toIso8601String(),
            'limit': 20,
          },
          history: const [],
          now: anchor,
        ),
      );

      expect(result.status, ToolExecutionStatus.failure);
      expect(result.errorMessage, 'calendar_unsupported');
      expect(result.data['permissionStatus'], 'unsupported');
      expect(result.data['events'], isEmpty);
    });
  });
}
