import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/shared/app_carousel.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final changes = <int>[];
  setUp(changes.clear);

  Future<void> mount(WidgetTester tester,
      {bool enabled = true, bool reduced = false, bool rtl = false}) async {
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduced),
        child: Directionality(
          textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
          child: Scaffold(
            body: AppCarousel(
              itemCount: 3,
              initialIndex: 1,
              autofocus: true,
              enabled: enabled,
              onPageChanged: changes.add,
              itemBuilder: (_, i) => Center(child: Text('第 ${i + 1} 张')),
              frameBuilder: (_, pages) => Column(children: [
                Expanded(child: pages),
                TextButton(onPressed: () {}, child: const Text('工具')),
              ]),
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('arrows work from a focused toolbar and stop at the last page',
      (tester) async {
    await mount(tester);
    expect(find.text('第 2 张').hitTestable(), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 36));
    expect(tester.getCenter(find.text('第 2 张')).dx, lessThan(400));
    await tester.pumpAndSettle();
    expect(find.text('第 3 张').hitTestable(), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(changes, [2]);
  });

  testWidgets('a quick opposite arrow reverses before crossing the midpoint',
      (tester) async {
    await mount(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 15));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(find.text('第 2 张').hitTestable(), findsOneWidget);
    expect(changes, isEmpty);
  });

  testWidgets('host lock blocks drag and keyboard until released',
      (tester) async {
    await mount(tester, enabled: false);
    await tester.drag(find.byType(PageView), const Offset(-550, 0));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(changes, isEmpty);
    await mount(tester);
    await tester.drag(find.byType(PageView), const Offset(550, 0));
    await tester.pumpAndSettle();
    expect(changes, [0]);
  });

  testWidgets('reduced motion jumps immediately and respects reading direction',
      (tester) async {
    await mount(tester, reduced: true, rtl: true);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(find.text('第 3 张').hitTestable(), findsOneWidget);
    expect(changes, [2]);
  });
}
