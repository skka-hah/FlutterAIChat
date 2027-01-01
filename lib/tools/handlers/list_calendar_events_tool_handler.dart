import '../../models/chat_message.dart';
import '../../models/tool/localized_tool_text.dart';
import '../../models/tool/tool_argument_property.dart';
import '../../models/tool/tool_argument_schema.dart';
import '../../models/tool/tool_definition.dart';
import '../../models/tool/tool_result.dart';
import '../../services/calendar/calendar_reader_service.dart';
import '../core/tool_argument_resolution.dart';
import '../core/tool_execution_context.dart';
import '../core/tool_handler.dart';

/// Handles validation, normalization, and execution for `list_calendar_events`.
class ListCalendarEventsToolHandler extends ToolHandler {
  static const String toolName = 'list_calendar_events';
  static const int defaultWindowDays = 7;
  static const int maxWindowDays = 90;
  static const int defaultLimit = CalendarReaderService.defaultLimit;
  static const int maxLimit = CalendarReaderService.maxLimit;

  ListCalendarEventsToolHandler({
    required CalendarEventsReader calendarEventsReader,
    DateTime Function()? nowProvider,
  })  : _calendarEventsReader = calendarEventsReader,
        _nowProvider = nowProvider;

  final CalendarEventsReader _calendarEventsReader;
  final DateTime Function()? _nowProvider;

  static const String _englishDescription =
      'Use this read-only tool to inspect the user\'s system calendar events '
      'within a date range—for example, checking today\'s or upcoming meetings, '
      'detecting schedule conflicts, or finding free time. Omitting startAt '
      'defaults to today 00:00 local time; omitting endAt defaults to 7 days '
      'after startAt. Maximum query span is 90 days and maximum limit is 50 '
      'events. Never fabricate calendar events if permission is denied or '
      'calendar access is unavailable.';

  static const String _chineseDescription =
      '只读工具，用于查看指定日期范围内的系统日历日程，例如查看今天或近期会议、检查日程冲突或寻找空闲时间。'
      '省略 startAt 时默认为今天本地 00:00，省略 endAt 时默认为 startAt 后 7 天；'
      '单次查询跨度不超过 90 天，最多返回 50 条。若权限被拒绝或系统日历不可用，严禁编造日程。';

  @override
  ToolDefinition get definition => const ToolDefinition(
        name: toolName,
        title: 'Read Calendar Events',
        localizedTitle: LocalizedToolText(
          english: 'Read Calendar Events',
          chinese: '查看日历日程',
        ),
        descriptionForModel: _englishDescription,
        localizedDescriptionForModel: LocalizedToolText(
          english: _englishDescription,
          chinese: _chineseDescription,
        ),
        parameters: {
          'startAt': 'string?',
          'endAt': 'string?',
          'query': 'string?',
          'limit': 'int?',
        },
        argumentSchema: ToolArgumentSchema(
          properties: {
            'startAt': ToolArgumentProperty.string(
              description:
                  'Optional range start as an ISO-8601 datetime or YYYY-MM-DD date (normalized to local 00:00:00). Defaults to today 00:00 local time.',
              localizedDescription: LocalizedToolText(
                english:
                    'Optional range start as an ISO-8601 datetime or YYYY-MM-DD date (normalized to local 00:00:00). Defaults to today 00:00 local time.',
                chinese:
                    '可选查询开始时间，支持 ISO-8601 时间字符串或 YYYY-MM-DD 日期（按本地当天 00:00:00 处理）。省略时默认为今天本地 00:00。',
              ),
            ),
            'endAt': ToolArgumentProperty.string(
              description:
                  'Optional range end as an ISO-8601 datetime or YYYY-MM-DD date (normalized to local 23:59:59). Defaults to 7 days after startAt. Maximum span is 90 days.',
              localizedDescription: LocalizedToolText(
                english:
                    'Optional range end as an ISO-8601 datetime or YYYY-MM-DD date (normalized to local 23:59:59). Defaults to 7 days after startAt. Maximum span is 90 days.',
                chinese:
                    '可选查询结束时间，支持 ISO-8601 时间字符串或 YYYY-MM-DD 日期（按本地当天 23:59:59 处理）。省略时默认为 startAt 后 7 天；最大跨度 90 天。',
              ),
            ),
            'query': ToolArgumentProperty.string(
              description:
                  'Optional case-insensitive keyword filter applied to event title or location.',
              localizedDescription: LocalizedToolText(
                english:
                    'Optional case-insensitive keyword filter applied to event title or location.',
                chinese: '可选关键词，不区分大小写匹配日程标题或地点。',
              ),
            ),
            'limit': ToolArgumentProperty.integer(
              description:
                  'Optional maximum number of events to return (1 to 50, default 20).',
              localizedDescription: LocalizedToolText(
                english:
                    'Optional maximum number of events to return (1 to 50, default 20).',
                chinese: '可选最大返回日程条数（1 到 50，默认 20）。',
              ),
            ),
          },
          required: [],
        ),
        supportedPlatforms: ['android', 'ios'],
        isConcurrencySafe: true,
        requiresConfirmation: false,
        deferLoading: true,
        deferredCategory: 'calendar',
        searchKeywords: [
          'calendar',
          'events',
          'schedule',
          'meetings',
          'agenda',
          '日历',
          '日程',
          '会议',
        ],
      );

  @override
  Future<ToolArgumentResolution> normalizeArguments({
    required Map<String, dynamic> rawArguments,
    required String userMessage,
    required List<ChatMessage> history,
    required DateTime now,
  }) async {
    final anchor = _nowProvider?.call() ?? now;

    final rawStartAt = rawArguments['startAt'];
    final DateTime startDateTime;
    if (rawStartAt == null ||
        (rawStartAt is String && rawStartAt.trim().isEmpty)) {
      startDateTime = DateTime(anchor.year, anchor.month, anchor.day);
    } else if (rawStartAt is! String) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_start_at',
        errorSummary: '查看日历日程失败：开始时间格式无效',
      );
    } else {
      final parsed = _parseRangeBoundary(
        rawStartAt,
        anchor: anchor,
        isEnd: false,
      );
      if (parsed == null) {
        return ToolArgumentResolution.invalid(
          errorCode: 'invalid_start_at',
          errorSummary: '查看日历日程失败：开始时间格式无效',
        );
      }
      startDateTime = parsed;
    }

    final rawEndAt = rawArguments['endAt'];
    final DateTime endDateTime;
    if (rawEndAt == null || (rawEndAt is String && rawEndAt.trim().isEmpty)) {
      endDateTime = _addDefaultWindow(startDateTime);
    } else if (rawEndAt is! String) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_end_at',
        errorSummary: '查看日历日程失败：结束时间格式无效',
      );
    } else {
      final parsed = _parseRangeBoundary(
        rawEndAt,
        anchor: anchor,
        isEnd: true,
      );
      if (parsed == null) {
        return ToolArgumentResolution.invalid(
          errorCode: 'invalid_end_at',
          errorSummary: '查看日历日程失败：结束时间格式无效',
        );
      }
      endDateTime = parsed;
    }

    if (!endDateTime.isAfter(startDateTime)) {
      return ToolArgumentResolution.invalid(
        errorCode: 'invalid_date_range',
        errorSummary: '查看日历日程失败：结束时间必须晚于开始时间',
        errorContextText:
            'endAt must be after startAt when querying calendar events.',
      );
    }

    if (endDateTime.difference(startDateTime) >
        const Duration(days: maxWindowDays)) {
      return ToolArgumentResolution.invalid(
        errorCode: 'range_too_large',
        errorSummary: '查看日历日程失败：单次查询时间范围不能超过 $maxWindowDays 天',
        errorContextText:
            'Calendar query range exceeds the $maxWindowDays-day maximum window. Narrow the date range and try again.',
      );
    }

    final rawQuery = rawArguments['query'];
    String? normalizedQuery;
    if (rawQuery != null) {
      if (rawQuery is! String) {
        return ToolArgumentResolution.invalid(
          errorCode: 'invalid_query',
          errorSummary: '查看日历日程失败：查询关键词格式无效',
        );
      }
      final trimmed = rawQuery.trim();
      if (trimmed.isNotEmpty) {
        normalizedQuery = trimmed;
      }
    }

    final rawLimit = rawArguments['limit'];
    var normalizedLimit = defaultLimit;
    if (rawLimit != null) {
      if (rawLimit is! num ||
          !rawLimit.isFinite ||
          rawLimit != rawLimit.truncate()) {
        return ToolArgumentResolution.invalid(
          errorCode: 'invalid_limit',
          errorSummary: '查看日历日程失败：返回条数限制必须是整数',
        );
      }
      final intLimit = rawLimit.toInt();
      if (intLimit < 1) {
        return ToolArgumentResolution.invalid(
          errorCode: 'invalid_limit',
          errorSummary: '查看日历日程失败：返回条数限制必须大于 0',
        );
      }
      normalizedLimit = intLimit.clamp(1, maxLimit);
    }

    return ToolArgumentResolution.valid({
      'startAt': startDateTime.toIso8601String(),
      'endAt': endDateTime.toIso8601String(),
      if (normalizedQuery != null) 'query': normalizedQuery,
      'limit': normalizedLimit,
    });
  }

  @override
  Future<ToolResult> execute(ToolExecutionContext context) async {
    final startAtRaw = context.arguments['startAt'];
    final endAtRaw = context.arguments['endAt'];
    final startAt = startAtRaw is String ? DateTime.tryParse(startAtRaw) : null;
    final endAt = endAtRaw is String ? DateTime.tryParse(endAtRaw) : null;
    if (startAt == null || endAt == null || !endAt.isAfter(startAt)) {
      return const ToolResult(
        toolName: toolName,
        status: ToolExecutionStatus.failure,
        summary: '查看日历日程失败：时间范围无效',
        errorMessage: 'invalid_date_range',
        data: {
          'status': 'failed',
          'reason': 'invalid_date_range',
        },
      );
    }

    final rawQuery = context.arguments['query'];
    final query = rawQuery is String && rawQuery.trim().isNotEmpty
        ? rawQuery.trim()
        : null;
    final rawLimit = context.arguments['limit'];
    final limit =
        (rawLimit is int ? rawLimit : defaultLimit).clamp(1, maxLimit);

    final outcome = await _calendarEventsReader(
      startAt: startAt,
      endAt: endAt,
      query: query,
      limit: limit,
    );

    final rangeStart = startAt.toIso8601String();
    final rangeEnd = endAt.toIso8601String();

    switch (outcome.status) {
      case CalendarReadStatus.ok:
        final bounded = outcome.events.take(limit).toList(growable: false);
        final truncated = outcome.truncated || outcome.events.length > limit;
        final summary = bounded.isEmpty
            ? '所选时间范围内无日历日程'
            : truncated
                ? '已读取 ${bounded.length} 条日历日程（已截断）'
                : '已读取 ${bounded.length} 条日历日程';
        return ToolResult(
          toolName: toolName,
          status: ToolExecutionStatus.success,
          summary: summary,
          data: {
            'status': CalendarReadStatus.ok.wireValue,
            'permissionStatus': 'granted',
            'rangeStart': rangeStart,
            'rangeEnd': rangeEnd,
            if (query != null) 'query': query,
            'limit': limit,
            'count': bounded.length,
            'truncated': truncated,
            'events': [for (final event in bounded) event.toJson()],
          },
        );
      case CalendarReadStatus.permissionDenied:
        return ToolResult(
          toolName: toolName,
          status: ToolExecutionStatus.failure,
          summary: '未获得系统日历读取权限，请在系统设置中开启日历权限后重试',
          errorMessage: 'permission_denied',
          data: {
            'status': CalendarReadStatus.permissionDenied.wireValue,
            'permissionStatus': CalendarReadStatus.permissionDenied.wireValue,
            'reason': 'permission_denied',
            'rangeStart': rangeStart,
            'rangeEnd': rangeEnd,
            if (query != null) 'query': query,
            'events': const <Map<String, dynamic>>[],
            'truncated': false,
            'message': outcome.message ??
                'Calendar read permission was denied. Ask the user to grant calendar access in system settings and do not fabricate events.',
          },
        );
      case CalendarReadStatus.unsupported:
        return ToolResult(
          toolName: toolName,
          status: ToolExecutionStatus.failure,
          summary: '当前平台不支持读取系统日历',
          errorMessage: 'calendar_unsupported',
          data: {
            'status': CalendarReadStatus.unsupported.wireValue,
            'permissionStatus': CalendarReadStatus.unsupported.wireValue,
            'reason': 'calendar_unsupported',
            'rangeStart': rangeStart,
            'rangeEnd': rangeEnd,
            if (query != null) 'query': query,
            'events': const <Map<String, dynamic>>[],
            'truncated': false,
            'message': outcome.message ??
                'System calendar access is unavailable on this platform. Inform the user and do not fabricate events.',
          },
        );
      case CalendarReadStatus.failed:
        return ToolResult(
          toolName: toolName,
          status: ToolExecutionStatus.failure,
          summary: '读取系统日历失败',
          errorMessage: 'calendar_read_failed',
          data: {
            'status': CalendarReadStatus.failed.wireValue,
            'permissionStatus': CalendarReadStatus.failed.wireValue,
            'reason': 'calendar_read_failed',
            'rangeStart': rangeStart,
            'rangeEnd': rangeEnd,
            if (query != null) 'query': query,
            'events': const <Map<String, dynamic>>[],
            'truncated': false,
            'message': outcome.message ??
                'Failed to read system calendar events. Inform the user and do not fabricate events.',
          },
        );
    }
  }
}

final RegExp _dateOnlyPattern = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$');

DateTime? _parseRangeBoundary(
  String rawValue, {
  required DateTime anchor,
  required bool isEnd,
}) {
  final trimmed = rawValue.trim();
  if (trimmed.isEmpty) {
    return null;
  }

  final relativeOffset = _extractRelativeKeywordOffset(trimmed);
  if (relativeOffset != null) {
    return _dayBoundary(
      anchor.year,
      anchor.month,
      anchor.day + relativeOffset,
      isEnd: isEnd,
    );
  }

  final dateMatch = _dateOnlyPattern.firstMatch(trimmed);
  if (dateMatch != null) {
    final year = int.parse(dateMatch.group(1)!);
    final month = int.parse(dateMatch.group(2)!);
    final day = int.parse(dateMatch.group(3)!);
    final candidate = _dayBoundary(year, month, day, isEnd: isEnd);
    if (candidate.year != year ||
        candidate.month != month ||
        candidate.day != day) {
      return null;
    }
    return candidate;
  }

  return DateTime.tryParse(trimmed);
}

int? _extractRelativeKeywordOffset(String trimmed) {
  switch (trimmed.toLowerCase()) {
    case 'today':
    case '今天':
      return 0;
    case 'tomorrow':
    case '明天':
      return 1;
    case 'yesterday':
    case '昨天':
      return -1;
    default:
      return null;
  }
}

DateTime _dayBoundary(
  int year,
  int month,
  int day, {
  required bool isEnd,
}) {
  return isEnd
      ? DateTime(year, month, day, 23, 59, 59, 999)
      : DateTime(year, month, day);
}

DateTime _addDefaultWindow(DateTime start) {
  if (start.isUtc) {
    return start.add(
      const Duration(days: ListCalendarEventsToolHandler.defaultWindowDays),
    );
  }
  return DateTime(
    start.year,
    start.month,
    start.day + ListCalendarEventsToolHandler.defaultWindowDays,
    start.hour,
    start.minute,
    start.second,
    start.millisecond,
    start.microsecond,
  );
}
