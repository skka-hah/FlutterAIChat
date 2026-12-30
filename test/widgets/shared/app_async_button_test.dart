import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/shared/app_async_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final variant in AppAsyncButtonVariant.values) {
    testWidgets(
        '${variant.name} keeps its bounds and only announces the active label',
        (tester) async {
      var calls = 0;
      Widget scene(
              {bool busy = false,
              bool disabled = false,
              bool reduced = false}) =>
          MaterialApp(
            theme: AppTheme.light(),
            themeAnimationDuration: Duration.zero,
            home: MediaQuery(
              data: MediaQueryData(
                  disableAnimations: reduced,
                  textScaler: const TextScaler.linear(1.7)),
              child: Scaffold(
                body: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 150),
                    child: AppAsyncButton(
                      label: '保存',
                      busyLabel: '正在保存设置',
                      variant: variant,
                      glyph: ActionGlyph.write,
                      busy: busy,
                      onPressed: disabled ? null : () => calls++,
                    ),
                  ),
                ),
              ),
            ),
          );

      await tester.pumpWidget(scene());
      await tester.pumpAndSettle();
      final button = find.byType(AppAsyncButton);
      final initial = tester.getRect(button);
      expect(initial.shortestSide, greaterThanOrEqualTo(44));
      expect(find.byType(ActionMark), findsNothing);
      expect(find.bySemanticsLabel('正在保存设置'), findsNothing);
      await tester.tap(find.text('保存'));
      await tester.pumpWidget(scene(busy: true));
      expect(calls, 1);
      expect(tester.getRect(button), initial);
      expect(find.bySemanticsLabel('保存'), findsNothing);
      expect(find.bySemanticsLabel('正在保存设置'), findsOneWidget);
      expect(tester.widget<ActionMark>(find.byType(ActionMark)).glyph,
          ActionGlyph.write);
      await tester.tap(button);
      await tester.pump(const Duration(milliseconds: 500));
      expect(calls, 1);
      expect(tester.binding.transientCallbackCount, greaterThan(0));
      await tester.pumpWidget(scene(busy: true, reduced: true));
      await tester.pumpAndSettle();
      expect(tester.binding.transientCallbackCount, 0);
      expect(find.bySemanticsLabel('正在保存设置'), findsOneWidget);
      await tester.pumpWidget(scene(disabled: true));
      await tester.pumpAndSettle();
      expect(find.byType(ActionMark), findsNothing);
      expect(tester.getRect(button), initial);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(calls, 1);
      await tester.pumpWidget(scene());
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(calls, 2);
      expect(tester.takeException(), isNull);
    });
  }
}
