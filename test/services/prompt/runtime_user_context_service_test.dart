import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/services/prompt/runtime_user_context_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('RuntimeUserContextService', () {
    test(
        'builds runtime user context with current time and optional AGENTS text',
        () async {
      final service = RuntimeUserContextService(
        nowProvider: () => DateTime.utc(2026, 4, 24, 9, 30, 7),
        agentsMdProvider: () async => 'Project rule: prefer AGENTS.md naming.',
        platformContextProvider: () => const [
          'Current runtime platform: Android phone app.',
          'Prefer compact, touch-friendly layouts that fit narrow mobile screens.',
        ],
      );

      final snapshot = await service.buildSnapshot();

      expect(snapshot.currentDateText, contains('2026-04-24T09:30:07+00:00'));
      expect(snapshot.agentsMdText, 'Project rule: prefer AGENTS.md naming.');
      expect(
        snapshot.additionalSections.join('\n'),
        contains('Current runtime platform: Android phone app.'),
      );
    });

    test('uses the device calendar day and signed fractional-hour offsets',
        () async {
      final instant = DateTime.utc(2026, 4, 24, 21, 3, 19);
      var offset = const Duration(hours: 5, minutes: 45);
      final service = RuntimeUserContextService(
        nowProvider: () => _LocalClockTime(instant, offset),
      );

      final east = await service.buildSnapshot(locale: PromptLocale.chinese);
      expect(east.currentDateText, '设备当前本地日期和时间为 2026-04-25T02:48:19+05:45。');

      offset = const Duration(hours: -3, minutes: -30);
      final west = await service.buildSnapshot();
      expect(west.currentDateText,
          'The current local date and time is 2026-04-24T17:33:19-03:30.');
    });

    test('resolves the workspace separately for each group and null binding',
        () async {
      final service = RuntimeUserContextService(
        workspaceIdResolver: (id) async =>
            id == 9 ? 'ws_20260602_a3k9qx' : null,
        platformContextProvider: () => const [],
      );

      for (final group in [1, 9, 1]) {
        final snapshot = await service.buildSnapshot(groupId: group);
        final workspace = snapshot.additionalSections
            .singleWhere((section) => section.contains('# currentWorkspace'));
        expect(
            workspace,
            contains(group == 9
                ? '/workspaces/ws_20260602_a3k9qx'
                : '/workspaces/.default'));
        expect(workspace,
            isNot(contains(group == 9 ? '.default' : 'ws_20260602_a3k9qx')));
      }
    });

    test('buildCurrentMonthYearLabel returns stable English month-year text',
        () {
      final service = RuntimeUserContextService(
        nowProvider: () => DateTime(2026, 4, 24, 9, 30),
      );

      expect(service.buildCurrentMonthYearLabel(), 'April 2026');
    });
  });
}

class _LocalClockTime extends Fake implements DateTime {
  _LocalClockTime(DateTime utc, this.timeZoneOffset)
      : _wallTime = utc.add(timeZoneOffset);

  final DateTime _wallTime;

  @override
  final Duration timeZoneOffset;

  @override
  int get year => _wallTime.year;

  @override
  int get month => _wallTime.month;

  @override
  int get day => _wallTime.day;

  @override
  int get hour => _wallTime.hour;

  @override
  int get minute => _wallTime.minute;

  @override
  int get second => _wallTime.second;
}
