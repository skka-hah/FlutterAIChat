import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/shared/app_item.dart';
import 'package:ai_chat/widgets/shared/app_surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

void main() {
  const title = '查询公开仓库的文档';
  const description = '可搜索公开仓库名称、目录和版本。';
  Widget scene(
          {VoidCallback? onTap,
          bool reduced = false,
          double scale = 1,
          Widget? trailing}) =>
      MaterialApp(
        theme: AppTheme.light(),
        home: MediaQuery(
          data: MediaQueryData(
              disableAnimations: reduced, textScaler: TextScaler.linear(scale)),
          child: Scaffold(
            body: Center(
              child: SizedBox(
                width: 320,
                child: AppSurface(
                  child: AppItem(
                    title: title,
                    onTap: onTap,
                    leading: const Icon(Icons.menu_book_outlined),
                    status: const Text('未连接'),
                    description: description,
                    trailing: trailing,
                  ),
                ),
              ),
            ),
          ),
        ),
      );

  for (final reduced in [false, true]) {
    testWidgets(
        'item keeps text anchored on press and cancels without opening (reduced $reduced)',
        (tester) async {
      var calls = 0;
      await tester.pumpWidget(scene(onTap: () => calls++, reduced: reduced));
      final row = find.byType(AppItem);
      final arrow = find.byIcon(LucideIcons.chevronRight);
      final start = tester.getCenter(arrow);
      final text = tester.getRect(find.text(title));
      expect(tester.getSize(row).height, greaterThanOrEqualTo(64));
      final gesture = await tester.startGesture(tester.getCenter(row));
      await tester.pump(const Duration(milliseconds: 110));
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.getCenter(arrow).dx,
          reduced ? start.dx : greaterThan(start.dx));
      expect(tester.getRect(find.text(title)), text);
      await gesture.cancel();
      await tester.pumpAndSettle();
      expect(tester.getCenter(arrow), start);
      expect(calls, 0);
      await tester.tap(find.text('未连接'));
      await tester.pumpAndSettle();
      expect(calls, 1);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(calls, 2);
    });
  }

  testWidgets(
      'large type wraps the identity and status without losing its action',
      (tester) async {
    var calls = 0;
    await tester.pumpWidget(scene(onTap: () => calls++, scale: 2));
    final row = find.byType(AppItem);
    expect(tester.getRect(find.text('未连接')).top,
        greaterThanOrEqualTo(tester.getRect(find.text(title)).bottom));
    expect(tester.getSemantics(row),
        containsSemantics(isButton: true, hasTapAction: true));
    await tester.tap(find.text(description));
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(scene(trailing: const Icon(Icons.lock_outline)));
    expect(find.byIcon(Icons.chevron_right_rounded), findsNothing);
    expect(find.byIcon(Icons.lock_outline), findsOneWidget);
    expect(tester.getSemantics(row), containsSemantics(hasTapAction: false));
  });
}
