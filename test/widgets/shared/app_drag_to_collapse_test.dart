import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/shared/app_drag_to_collapse.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final header = find.text('拖动手柄');
  final panel = find.byKey(const ValueKey('surface'));
  late int collapsed;

  setUp(() => collapsed = 0);

  Future<void> mount(WidgetTester tester, {bool reduce = false}) async {
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduce),
        child: Scaffold(
          body: Center(
            child: AppDragToCollapse(
              onCollapsed: () => collapsed++,
              builder: (_, handle, collapse, moving) => SizedBox(
                key: const ValueKey('surface'),
                height: 250,
                width: 300,
                child: Column(children: [
                  handle(const SizedBox(
                    height: 56,
                    child: Center(child: Text('拖动手柄')),
                  )),
                  TextButton(onPressed: collapse, child: const Text('收起')),
                  Text(moving ? '移动中' : '停靠'),
                ]),
              ),
            ),
          ),
        ),
      ),
    ));
  }

  testWidgets('handle follows the pointer and a short release springs back',
      (tester) async {
    await mount(tester);
    final top = tester.getTopLeft(panel).dy;
    final gesture = await tester.startGesture(tester.getCenter(header));
    await gesture.moveBy(const Offset(0, 28));
    await tester.pump();
    expect(tester.getTopLeft(panel).dy, closeTo(top + 28, .1));
    expect(find.text('移动中'), findsOneWidget);
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 55));
    expect(tester.getTopLeft(panel).dy, inExclusiveRange(top, top + 28));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(panel).dy, top);
    expect(find.text('停靠'), findsOneWidget);
    expect(collapsed, 0);
  });

  testWidgets('grabbing a closing surface stops it and reverses from its pose',
      (tester) async {
    await mount(tester);
    final top = tester.getTopLeft(panel).dy;
    await tester.tap(find.text('收起'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 45));
    final current = tester.getTopLeft(panel).dy;
    expect(current, inExclusiveRange(top + 36, top + 250));
    final gesture = await tester.startGesture(tester.getCenter(header));
    await tester.pump(const Duration(milliseconds: 50));
    expect(tester.getTopLeft(panel).dy, current);
    await gesture.moveBy(const Offset(0, -22));
    await tester.pump();
    expect(tester.getTopLeft(panel).dy, closeTo(current - 22, .1));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(panel).dy, top);
    expect(collapsed, 0);
  });

  testWidgets('cancel returns home and only a completed exit notifies once',
      (tester) async {
    await mount(tester);
    final top = tester.getTopLeft(panel).dy;
    final gesture = await tester.startGesture(tester.getCenter(header));
    await gesture.moveBy(const Offset(0, 80));
    await tester.pump();
    await gesture.cancel();
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(panel).dy, top);
    expect(collapsed, 0);
    await tester.drag(header, const Offset(0, 60));
    await tester.pump();
    expect(collapsed, 0);
    await tester.pumpAndSettle();
    expect(collapsed, 1);
  });

  testWidgets('a short flick carries its release velocity into dismissal',
      (tester) async {
    await mount(tester);
    final gesture = await tester.startGesture(tester.getCenter(header));
    for (var i = 1; i <= 4; i++) {
      await gesture.moveBy(const Offset(0, 8),
          timeStamp: Duration(milliseconds: 10 * i));
    }
    await gesture.up(timeStamp: const Duration(milliseconds: 41));
    await tester.pumpAndSettle();
    expect(collapsed, 1);
  });

  testWidgets('reduced motion skips travel and settles without a spring',
      (tester) async {
    await mount(tester, reduce: true);
    final top = tester.getTopLeft(panel).dy;
    final gesture = await tester.startGesture(tester.getCenter(header));
    await gesture.moveBy(const Offset(0, 60));
    await tester.pump();
    expect(tester.getTopLeft(panel).dy, top);
    await gesture.up();
    await tester.pump();
    expect(collapsed, 1);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('turning on reduced motion settles an active exit once',
      (tester) async {
    await mount(tester);
    await tester.drag(header, const Offset(0, 50));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 48));
    expect(collapsed, 0);
    await mount(tester, reduce: true);
    await tester.pump();
    expect(collapsed, 1);
    await tester.pumpAndSettle();
    expect(collapsed, 1);
  });
}
