import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/widgets/shared/app_settings_row.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

Widget _settings(
  List<AppSettingsRow> rows, {
  AppThemeSpec? theme,
  double width = 390,
  double scale = 1,
}) =>
    MaterialApp(
      theme: AppTheme.fromSpec(theme ?? AppThemeSpec.light()),
      home: Scaffold(
        body: MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(scale)),
          child: SizedBox(
            width: width,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Column(mainAxisSize: MainAxisSize.min, children: rows),
            ),
          ),
        ),
      ),
    );

void main() {
  final rows = find.byType(AppSettingsRow);
  final arrows = find.byIcon(LucideIcons.chevronRight);

  testWidgets('labels, previews and arrows respect the same panel margins',
      (tester) async {
    await tester.pumpWidget(_settings([
      AppSettingsRow(title: '模型', value: 'Sonnet', onTap: () {}),
      AppSettingsRow(title: '性格', description: '简洁直接', onTap: () {}),
      AppSettingsRow(title: '已交办的任务', onTap: () {}),
    ]));

    for (final text in ['模型', '性格', '简洁直接', '已交办的任务']) {
      expect(tester.getTopLeft(find.text(text)).dx, 20);
    }
    expect(arrows, findsNWidgets(3));
    for (var row = 0; row < 3; row++) {
      expect(tester.getSize(rows.at(row)).height, greaterThanOrEqualTo(44));
      expect(tester.getTopRight(arrows.at(row)).dx, 370);
    }
    expect(tester.getTopLeft(find.text('简洁直接')).dy,
        greaterThanOrEqualTo(tester.getBottomLeft(find.text('性格')).dy));
  });

  for (final theme in AppThemeSpec.builtInThemes()) {
    testWidgets(
        'long values at 320 and double type stay accessible in ${theme.id}',
        (tester) async {
      const name = '模型服务商 / very-long-conversation-model-2026-12-30';
      var calls = 0;
      await tester.pumpWidget(_settings([
        AppSettingsRow(title: '模型', value: name, onTap: () => calls++),
      ], theme: theme, width: 320, scale: 2));

      expect(tester.takeException(), isNull);
      final value = tester.getRect(find.text(name));
      expect(value.left, greaterThan(tester.getTopRight(find.text('模型')).dx));
      expect(value.right, lessThan(tester.getTopLeft(arrows).dx));
      expect(tester.getTopRight(arrows).dx, 300);
      expect(tester.getSemantics(rows).label, contains(name));
      await tester.tap(find.text(name));
      await tester.pumpAndSettle();
      expect(calls, 1);
    });
  }

  testWidgets('a single action covers the preview, margins, arrow and keyboard',
      (tester) async {
    var calls = 0;
    await tester.pumpWidget(_settings([
      AppSettingsRow(title: '性格', description: '简洁直接', onTap: () => calls++),
    ]));
    expect(tester.getSemantics(rows),
        containsSemantics(isButton: true, isEnabled: true, hasTapAction: true));
    final rect = tester.getRect(rows);
    await tester.tapAt(rect.topLeft + const Offset(1, 1));
    await tester.tap(find.text('简洁直接'));
    await tester.tap(arrows);
    await tester.tapAt(rect.bottomRight - const Offset(1, 1));
    await tester.pumpAndSettle();
    expect(calls, 4);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(calls, 5);
  });

  testWidgets('disabled rows keep the value and expose no navigation',
      (tester) async {
    await tester.pumpWidget(_settings([
      const AppSettingsRow(title: '模型', value: 'Sonnet', onTap: null),
    ]));
    expect(arrows, findsNothing);
    expect(find.text('Sonnet'), findsOneWidget);
    expect(
      tester.getSemantics(rows),
      containsSemantics(
        isButton: true,
        hasEnabledState: true,
        isEnabled: false,
        hasTapAction: false,
      ),
    );
  });
}
