import 'package:flutter/services.dart';

/// Normalized status returned by the host calendar read bridge.
enum CalendarReadStatus {
  ok('ok'),
  permissionDenied('permission_denied'),
  unsupported('unsupported'),
  failed('failed');

  const CalendarReadStatus(this.wireValue);

  final String wireValue;
}

/// Compact summary of one system calendar event instance.
class CalendarEventSummary {
  const CalendarEventSummary({
    required this.id,
    required this.title,
    required this.startAt,
    required this.endAt,
    this.allDay = false,
    this.location,
    this.calendarName,
  });

  final String id;
  final String title;
  final String startAt;
  final String endAt;
  final bool allDay;
  final String? location;
  final String? calendarName;

  Map<String, dynamic> toJson() {
    final normalizedLocation = location?.trim();
    final normalizedCalendarName = calendarName?.trim();
    return {
      'id': id,
      'title': title,
      'startAt': startAt,
      'endAt': endAt,
      'allDay': allDay,
      if (normalizedLocation != null && normalizedLocation.isNotEmpty)
        'location': normalizedLocation,
      if (normalizedCalendarName != null && normalizedCalendarName.isNotEmpty)
        'calendarName': normalizedCalendarName,
    };
  }

  static CalendarEventSummary? tryFromMap(Map<Object?, Object?> raw) {
    final startAt = _optionalTrimmedString(raw['startAt']);
    final endAt = _optionalTrimmedString(raw['endAt']);
    if (startAt == null || endAt == null) {
      return null;
    }
    final rawId = raw['id'];
    final id = rawId == null ? '' : rawId.toString().trim();
    final title = (raw['title'] is String ? raw['title'] as String : '').trim();
    return CalendarEventSummary(
      id: id,
      title: title,
      startAt: startAt,
      endAt: endAt,
      allDay: raw['allDay'] == true,
      location: _optionalTrimmedString(raw['location']),
      calendarName: _optionalTrimmedString(raw['calendarName']),
    );
  }
}

/// Outcome returned by [CalendarReaderService.listEvents].
class CalendarReadOutcome {
  const CalendarReadOutcome({
    required this.status,
    this.events = const <CalendarEventSummary>[],
    this.truncated = false,
    this.message,
  });

  final CalendarReadStatus status;
  final List<CalendarEventSummary> events;
  final bool truncated;
  final String? message;
}

/// Callback that reads system calendar events within `[startAt, endAt]`.
typedef CalendarEventsReader = Future<CalendarReadOutcome> Function({
  required DateTime startAt,
  required DateTime endAt,
  String? query,
  int limit,
});

/// Read-only bridge to the native Android and iOS calendar stores.
class CalendarReaderService {
  static const String channelName = 'ai_chat/host_tools';
  static const String methodName = 'listCalendarEvents';
  static const int defaultLimit = 20;
  static const int maxLimit = 50;

  const CalendarReaderService({
    MethodChannel channel = const MethodChannel(channelName),
  }) : _channel = channel;

  final MethodChannel _channel;

  /// Queries calendar events overlapping `[startAt, endAt]`.
  ///
  /// When [allowPermissionPrompt] is `false`, background callers never trigger
  /// an OS permission dialog and instead receive [CalendarReadStatus.permissionDenied]
  /// if calendar access has not already been granted.
  ///
  /// Missing native handlers (such as Web, desktop, or unmocked tests) degrade
  /// cleanly to [CalendarReadStatus.unsupported].
  Future<CalendarReadOutcome> listEvents({
    required DateTime startAt,
    required DateTime endAt,
    String? query,
    int limit = defaultLimit,
    bool allowPermissionPrompt = true,
  }) async {
    final clampedLimit = limit.clamp(1, maxLimit);
    final normalizedQuery = _optionalTrimmedString(query);
    try {
      final response = await _channel.invokeMapMethod<Object?, Object?>(
        methodName,
        <String, Object?>{
          'beginTimeMillis': startAt.millisecondsSinceEpoch,
          'endTimeMillis': endAt.millisecondsSinceEpoch,
          'limit': clampedLimit,
          if (normalizedQuery != null) 'query': normalizedQuery,
          if (!allowPermissionPrompt) 'allowPermissionPrompt': false,
        },
      );
      if (response == null) {
        return const CalendarReadOutcome(
          status: CalendarReadStatus.failed,
          message: 'empty_response',
        );
      }

      final status = _optionalTrimmedString(response['status']);
      final message = _optionalTrimmedString(response['message']);
      switch (status) {
        case 'ok':
          final rawEvents = response['events'];
          final parsed = <CalendarEventSummary>[];
          if (rawEvents is List) {
            for (final item in rawEvents) {
              if (item is Map<Object?, Object?>) {
                final summary = CalendarEventSummary.tryFromMap(item);
                if (summary != null) {
                  parsed.add(summary);
                }
              }
            }
          }
          final truncated =
              response['truncated'] == true || parsed.length > clampedLimit;
          return CalendarReadOutcome(
            status: CalendarReadStatus.ok,
            events: List<CalendarEventSummary>.unmodifiable(
              parsed.take(clampedLimit),
            ),
            truncated: truncated,
            message: message,
          );
        case 'permission_denied':
          return CalendarReadOutcome(
            status: CalendarReadStatus.permissionDenied,
            message: message ?? 'read_calendar_permission_denied',
          );
        case 'unsupported':
          return CalendarReadOutcome(
            status: CalendarReadStatus.unsupported,
            message: message ?? 'calendar_unsupported',
          );
        default:
          return CalendarReadOutcome(
            status: CalendarReadStatus.failed,
            message: message ?? 'calendar_read_failed',
          );
      }
    } on MissingPluginException {
      return const CalendarReadOutcome(
        status: CalendarReadStatus.unsupported,
        message: 'calendar_plugin_unavailable',
      );
    } on PlatformException catch (error) {
      final code = error.code.trim();
      if (code == 'permission_denied') {
        return CalendarReadOutcome(
          status: CalendarReadStatus.permissionDenied,
          message: _optionalTrimmedString(error.message) ?? code,
        );
      }
      if (code == 'unsupported') {
        return CalendarReadOutcome(
          status: CalendarReadStatus.unsupported,
          message: _optionalTrimmedString(error.message) ?? code,
        );
      }
      return CalendarReadOutcome(
        status: CalendarReadStatus.failed,
        message: _optionalTrimmedString(error.message) ??
            (code.isNotEmpty ? code : 'calendar_platform_error'),
      );
    } catch (error) {
      return CalendarReadOutcome(
        status: CalendarReadStatus.failed,
        message: error.toString(),
      );
    }
  }
}

String? _optionalTrimmedString(Object? value) {
  if (value is! String) {
    return null;
  }
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}
