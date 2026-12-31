import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/shared/app_compact_switch.dart';
import 'package:ai_chat/widgets/shared/app_settings_row.dart';
import 'package:ai_chat/widgets/shared/app_surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

void main() {
  testWidgets('a full row toggles its switch once from either target',
      (tester) async {
    final changes = <bool>[];
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: StatefulBuilder(
            builder: (_, setState) => AppSettingsRow.toggle(
                  title: '后台任务提醒',
                  trailing: AppCompactSwitch(
                    value: changes.lastOrNull ?? false,
                    onChanged: (next) => setState(() => changes.add(next)),
                  ),
                )),
      ),
    ));
    await tester.tap(find.text('后台任务提醒'));
    await tester.pumpAndSettle();
    expect(changes, [true]);
    await tester.tap(find.byType(AppCompactSwitch));
    await tester.pumpAndSettle();
    expect(changes, [true, false]);
  });

  testWidgets(
      'fixed trailing controls stay aligned with a large title on narrow screens',
      (tester) async {
    tester.view.physicalSize = const Size(320, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: Column(children: [
            AppSettingsRow.toggle(
              title: '跨对话使用',
              trailing: AppCompactSwitch(value: false, onChanged: (_) {}),
            ),
            AppSettingsRow(
              title: '远程连接',
              onTap: () {},
            ),
          ]),
        ),
      ),
    ));
    for (final (title, target) in [
      ('跨对话使用', find.byType(AppCompactSwitch)),
      ('远程连接', find.byIcon(LucideIcons.chevronRight)),
    ]) {
      final label = tester.getRect(find.text(title));
      final control = tester.getRect(target);
      expect(control.left, greaterThan(label.right));
      expect(control.center.dy, closeTo(label.center.dy, 1));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('settings row renders AppBadge trailing cleanly', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(
          body: AppSettingsRow(
            title: '执行模式',
            description: '当前自动化策略',
            trailing: AppBadge(label: '平衡'),
          ),
        ),
      ),
    );

    expect(find.text('平衡'), findsOneWidget);
    expect(find.byType(AppBadge), findsOneWidget);
  });

  testWidgets('settings row exposes action semantics only when tappable', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Column(
            children: [
              const AppSettingsRow(
                title: '当前 Provider',
                description: '展示项',
                trailing: AppBadge(label: 'Claude'),
              ),
              AppSettingsRow(
                title: '执行模式',
                description: '可点击项',
                onTap: () {},
                trailing: const AppBadge(label: '平衡'),
              ),
            ],
          ),
        ),
      ),
    );

    expect(
        find.byKey(const ValueKey('settings-row-action-执行模式')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-row-display-当前 Provider')),
        findsOneWidget);
  });

  testWidgets('settings row action uses outer interaction shell key', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: AppSettingsRow(
            title: '执行模式',
            description: '当前自动化策略',
            onTap: () {},
            trailing: const Text('平衡'),
          ),
        ),
      ),
    );

    expect(
        find.byKey(const ValueKey('settings-row-shell-执行模式')), findsOneWidget);
  });
}
