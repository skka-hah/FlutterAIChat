import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/calendar/calendar_reader_service.dart';
import 'package:ai_chat/services/default_tool_adapters.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const channel = MethodChannel(CalendarReaderService.channelName);
  const service = CalendarReaderService();

  final start = DateTime.utc(2026, 4, 20, 0, 0, 0);
  final end = DateTime.utc(2026, 4, 27, 0, 0, 0);

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  group('CalendarReaderService', () {
    test('forwards range, query, and clamped limit and parses events',
        () async {
      MethodCall? received;
      messenger.setMockMethodCallHandler(channel, (call) async {
        received = call;
        return <String, Object?>{
          'status': 'ok',
          'truncated': false,
          'events': <Map<String, Object?>>[
            {
              'id': 'evt_1',
              'title': '  产品评审  ',
              'startAt': '2026-04-20T10:00:00+08:00',
              'endAt': '2026-04-20T11:00:00+08:00',
              'allDay': false,
              'location': ' 3楼会议室 ',
              'calendarName': ' 工作 ',
            },
            {
              'id': 'evt_2',
              'title': '公司团建',
              'startAt': '2026-04-21T00:00:00Z',
              'endAt': '2026-04-22T00:00:00Z',
              'allDay': true,
              'location': '   ',
              'calendarName': null,
            },
          ],
        };
      });

      final outcome = await service.listEvents(
        startAt: start,
        endAt: end,
        query: '  评审 ',
        limit: 99,
      );

      expect(received?.method, CalendarReaderService.methodName);
      expect(received?.arguments, {
        'beginTimeMillis': start.millisecondsSinceEpoch,
        'endTimeMillis': end.millisecondsSinceEpoch,
        'limit': CalendarReaderService.maxLimit,
        'query': '评审',
      });
      expect(outcome.status, CalendarReadStatus.ok);
      expect(outcome.truncated, isFalse);
      expect(outcome.events, hasLength(2));
      expect(outcome.events[0].toJson(), {
        'id': 'evt_1',
        'title': '产品评审',
        'startAt': '2026-04-20T10:00:00+08:00',
        'endAt': '2026-04-20T11:00:00+08:00',
        'allDay': false,
        'location': '3楼会议室',
        'calendarName': '工作',
      });
      expect(outcome.events[1].toJson(), {
        'id': 'evt_2',
        'title': '公司团建',
        'startAt': '2026-04-21T00:00:00Z',
        'endAt': '2026-04-22T00:00:00Z',
        'allDay': true,
      });
    });

    test('returns empty ok outcome and omits blank query', () async {
      MethodCall? received;
      messenger.setMockMethodCallHandler(channel, (call) async {
        received = call;
        return <String, Object?>{
          'status': 'ok',
          'truncated': false,
          'events': const <Object?>[],
        };
      });

      final outcome = await service.listEvents(
        startAt: start,
        endAt: end,
        query: '   ',
      );

      expect(
        (received?.arguments as Map<Object?, Object?>).containsKey('query'),
        isFalse,
      );
      expect(outcome.status, CalendarReadStatus.ok);
      expect(outcome.events, isEmpty);
      expect(outcome.truncated, isFalse);
    });

    test('forwards allowPermissionPrompt=false for silent background reads',
        () async {
      MethodCall? received;
      messenger.setMockMethodCallHandler(channel, (call) async {
        received = call;
        return <String, Object?>{
          'status': 'permission_denied',
          'message': 'read_calendar_permission_denied',
        };
      });

      final outcome = await service.listEvents(
        startAt: start,
        endAt: end,
        allowPermissionPrompt: false,
      );

      expect(received?.arguments, {
        'beginTimeMillis': start.millisecondsSinceEpoch,
        'endTimeMillis': end.millisecondsSinceEpoch,
        'limit': CalendarReaderService.defaultLimit,
        'allowPermissionPrompt': false,
      });
      expect(outcome.status, CalendarReadStatus.permissionDenied);
    });

    test('preserves host truncated flag and caps oversized host lists',
        () async {
      messenger.setMockMethodCallHandler(channel, (_) async {
        return <String, Object?>{
          'status': 'ok',
          'truncated': false,
          'events': [
            for (var i = 0; i < 4; i++)
              {
                'id': 'e$i',
                'title': 'Meeting $i',
                'startAt': '2026-04-20T0${i + 1}:00:00Z',
                'endAt': '2026-04-20T0${i + 2}:00:00Z',
                'allDay': false,
              },
          ],
        };
      });

      final outcome = await service.listEvents(
        startAt: start,
        endAt: end,
        limit: 2,
      );

      expect(outcome.status, CalendarReadStatus.ok);
      expect(outcome.events, hasLength(2));
      expect(outcome.truncated, isTrue);
    });

    test('maps permission_denied responses and PlatformExceptions cleanly',
        () async {
      messenger.setMockMethodCallHandler(channel, (_) async {
        return <String, Object?>{
          'status': 'permission_denied',
          'message': 'user_declined',
        };
      });

      final denied = await service.listEvents(startAt: start, endAt: end);
      expect(denied.status, CalendarReadStatus.permissionDenied);
      expect(denied.message, 'user_declined');

      messenger.setMockMethodCallHandler(channel, (_) async {
        throw PlatformException(
          code: 'permission_denied',
          message: 'Calendar access denied',
        );
      });

      final deniedException =
          await service.listEvents(startAt: start, endAt: end);
      expect(deniedException.status, CalendarReadStatus.permissionDenied);
      expect(deniedException.message, 'Calendar access denied');
    });

    test('degrades MissingPluginException to unsupported', () async {
      // No mock handler registered simulates Web/desktop where channel is absent.
      final outcome = await service.listEvents(startAt: start, endAt: end);
      expect(outcome.status, CalendarReadStatus.unsupported);
      expect(outcome.events, isEmpty);
    });

    test('maps null reply and unexpected errors to failed', () async {
      messenger.setMockMethodCallHandler(channel, (_) async => null);
      final empty = await service.listEvents(startAt: start, endAt: end);
      expect(empty.status, CalendarReadStatus.failed);
      expect(empty.message, 'empty_response');

      messenger.setMockMethodCallHandler(channel, (_) async {
        throw PlatformException(code: 'query_error', message: 'db locked');
      });
      final failed = await service.listEvents(startAt: start, endAt: end);
      expect(failed.status, CalendarReadStatus.failed);
      expect(failed.message, 'db locked');
    });

    test(
        'buildDefaultCalendarEventCreator falls back cleanly on MissingPluginException and reports eventkit_saved',
        () async {
      String? copiedText;
      final creator = buildDefaultCalendarEventCreator(
        clipboardWriter: (text) async => copiedText = text,
      );

      // MissingPluginException when host bridge is absent must not crash.
      final fallbackResult = await creator(
        title: '起床收拾东西',
        startAt: '2027-01-02T08:00:00+08:00',
        endAt: '2027-01-02T08:30:00+08:00',
      );
      expect(fallbackResult.status, ToolExecutionStatus.success);
      expect(fallbackResult.data['launchMode'], 'clipboard_fallback');
      expect(fallbackResult.data['hostMessage'], 'missing_host_bridge');
      expect(copiedText, contains('起床收拾东西'));

      // Direct EventKit save reports direct calendar confirmation.
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'launchHostIntent');
        return <String, Object?>{
          'status': 'launched',
          'message': 'eventkit_saved',
        };
      });
      final savedResult = await creator(
        title: '起床收拾东西',
        startAt: '2027-01-02T08:00:00+08:00',
        endAt: '2027-01-02T08:30:00+08:00',
      );
      expect(savedResult.status, ToolExecutionStatus.success);
      expect(savedResult.summary, '已添加到系统日历：起床收拾东西');
      expect(savedResult.data['launchMode'], 'eventkit_saved');
    });
  });
}
