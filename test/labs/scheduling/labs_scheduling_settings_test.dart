import 'package:ai_chat/labs/scheduling/labs_power_settings_service.dart';
import 'package:ai_chat/labs/scheduling/labs_scheduling_settings.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const channel = LabsPowerSettingsService.platformChannel;
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  testWidgets('hides Labs scheduling group when host does not support it',
      (tester) async {
    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(body: LabsSchedulingSettings()),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('labs-scheduling-settings')), findsNothing);
  });

  testWidgets(
      'displays Labs exact-alarm status, toggles AlarmClock mode, and invokes battery/autostart actions',
      (tester) async {
    var ignoringBattery = false;
    var useAlarmClock = false;
    final invoked = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      invoked.add(call.method);
      switch (call.method) {
        case 'getStatus':
          return {
            'supported': true,
            'ignoringBatteryOptimizations': ignoringBattery,
            'canScheduleExactAlarms': true,
            'useAlarmClock': useAlarmClock,
            'oemLabel': 'Xiaomi',
          };
        case 'setUseAlarmClock':
          useAlarmClock = (call.arguments as Map)['enabled'] == true;
          return {
            'supported': true,
            'ignoringBatteryOptimizations': ignoringBattery,
            'canScheduleExactAlarms': true,
            'useAlarmClock': useAlarmClock,
            'oemLabel': 'Xiaomi',
          };
        case 'requestIgnoreBatteryOptimizations':
          ignoringBattery = true;
          return true;
        case 'openAutostartSettings':
          return true;
      }
      return null;
    });

    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(
          body: SingleChildScrollView(child: LabsSchedulingSettings()),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(
        find.byKey(const ValueKey('labs-scheduling-settings')), findsOneWidget);
    expect(find.text('已就绪'), findsOneWidget);
    expect(find.text('去开启'), findsOneWidget);
    expect(find.textContaining('Xiaomi'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('labs-alarm-clock-toggle')));
    await tester.pumpAndSettle();
    expect(useAlarmClock, isTrue);

    await tester.tap(find.byKey(const ValueKey('labs-battery-whitelist-row')));
    await tester.pumpAndSettle();
    expect(find.text('已加入'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('labs-autostart-row')));
    await tester.pumpAndSettle();
    expect(
      invoked,
      containsAllInOrder([
        'getStatus',
        'setUseAlarmClock',
        'requestIgnoreBatteryOptimizations',
        'openAutostartSettings',
      ]),
    );
  });
}
