import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/default_tool_adapters.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('buildDefaultReminderCreator EventKit & dueTimeMillis', () {
    test('reminder creator forwards dueTimeMillis alongside hour and minutes',
        () async {
      late HostIntentRequest capturedRequest;
      final creator = buildDefaultReminderCreator(
        launchIntent: (request) async {
          capturedRequest = request;
          return const HostIntentResult(
            status: HostIntentStatus.launched,
            message: 'intent_launched',
          );
        },
      );

      const dueAt = '2026-03-31T20:00:00+08:00';
      final result = await creator(
        title: '交周报',
        dueAt: dueAt,
      );

      expect(result.status, ToolExecutionStatus.success);
      expect(capturedRequest.arguments['hour'], 20);
      expect(capturedRequest.arguments['minutes'], 0);
      expect(
        capturedRequest.arguments['dueTimeMillis'],
        DateTime.parse(dueAt).millisecondsSinceEpoch,
      );
    });

    test('reminder creator recognizes iOS eventkit_reminder_saved directly',
        () async {
      var clipboardCalled = false;
      final creator = buildDefaultReminderCreator(
        launchIntent: (request) async {
          expect(request.action, 'create_reminder');
          expect(request.arguments['title'], '交周报');
          expect(request.arguments['dueTimeMillis'], isA<int>());
          return const HostIntentResult(
            status: HostIntentStatus.launched,
            message: 'eventkit_reminder_saved',
          );
        },
        clipboardWriter: (_) async {
          clipboardCalled = true;
        },
      );

      final result = await creator(
        title: '交周报',
        dueAt: '2026-03-31T20:00:00+08:00',
        note: '提前十分钟',
      );

      expect(clipboardCalled, isFalse);
      expect(result.status, ToolExecutionStatus.success);
      expect(result.summary, '已添加到系统提醒事项：交周报');
      expect(result.data['launchStatus'], 'launched');
      expect(result.data['launchMode'], 'eventkit_saved');
      expect(result.data['hostMessage'], 'eventkit_reminder_saved');
    });

    test(
        'reminder creator returns explicit failure on reminder_permission_denied without clipboard fallback',
        () async {
      var clipboardCalled = false;
      final creator = buildDefaultReminderCreator(
        launchIntent: (request) async => const HostIntentResult(
          status: HostIntentStatus.failed,
          message: 'reminder_permission_denied',
        ),
        clipboardWriter: (_) async {
          clipboardCalled = true;
        },
      );

      final result = await creator(
        title: '交周报',
        dueAt: '2026-03-31T20:00:00+08:00',
        note: '提前十分钟',
      );

      expect(clipboardCalled, isFalse);
      expect(result.status, ToolExecutionStatus.failure);
      expect(result.errorMessage, 'permission_denied');
      expect(result.summary, '未获得系统提醒事项权限，请在系统设置中开启后重试');
      expect(result.data['reason'], 'permission_denied');
      expect(result.data['hostMessage'], 'reminder_permission_denied');
      expect(result.data.containsKey('fallbackAction'), isFalse);
      expect(result.data.containsKey('fallbackText'), isFalse);
    });
  });
}
