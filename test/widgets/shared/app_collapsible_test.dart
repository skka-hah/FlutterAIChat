import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/shared/app_collapsible.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('disclosure reverses in place and immediately retires actions',
      (tester) async {
    var expanded = false;
    var actions = 0;
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: StatefulBuilder(
              builder: (_, update) => AppCollapsible(
                    expanded: expanded,
                    onChanged: (value) => update(() => expanded = value),
                    header: const Text('文件'),
                    child: SizedBox(
                        height: 128,
                        child: TextButton(
                            focusNode: focus,
                            onPressed: () => actions++,
                            child: const Text('详情'))),
                  )),
        )));
    final header = find.text('文件');
    final detail = find.text('详情');
    final anchor = tester.getTopLeft(header);
    double height() => tester.getSize(find.byType(AppCollapsible)).height;
    final initial = height();
    expect(detail, findsNothing);
    await tester.tap(header);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final partial = height();
    expect(partial, inExclusiveRange(initial, initial + 128));
    focus.requestFocus();
    await tester.pump();
    expect(focus.hasFocus, isTrue);
    expect(find.semantics.byLabel('详情'), findsOneWidget);
    await tester.tap(header);
    await tester.pump();
    expect(height(), closeTo(partial, .01));
    expect(focus.canRequestFocus, isFalse);
    expect(detail.hitTestable(), findsNothing);
    expect(find.semantics.byLabel('详情'), findsNothing);
    await tester.pump(const Duration(milliseconds: 50));
    expect(height(), lessThan(partial));
    await tester.tap(header);
    await tester.pumpAndSettle();
    expect(height(), closeTo(initial + 128, .01));
    expect(tester.getTopLeft(header), anchor);
    await tester.tap(detail);
    expect(actions, 1);
    await tester.tap(header);
    await tester.pumpAndSettle();
    expect(detail, findsNothing);
  });

  testWidgets('toggling reduced motion finishes the transition without replay',
      (tester) async {
    final field = FocusNode();
    addTearDown(field.dispose);
    Future<void> show({required bool open, bool reduce = false}) =>
        tester.pumpWidget(MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: MediaQuery(
              data: MediaQueryData(disableAnimations: reduce),
              child: AppCollapsible(
                expanded: open,
                onChanged: (_) {},
                header: const Text('详情'),
                child:
                    SizedBox(height: 120, child: TextField(focusNode: field)),
              ),
            ),
          ),
        ));
    double height() => tester.getSize(find.byType(AppCollapsible)).height;
    await show(open: false);
    final closed = height();
    await show(open: true);
    await tester.pump(const Duration(milliseconds: 40));
    expect(height(), inExclusiveRange(closed, closed + 120));
    await tester.enterText(find.byType(TextField), '保留草稿');
    for (final reduce in [true, false]) {
      await show(open: true, reduce: reduce);
      expect(height(), closed + 120);
      expect(field.hasFocus, isTrue);
      expect(find.text('保留草稿'), findsOneWidget);
    }
    await show(open: false);
    await tester.pump(const Duration(milliseconds: 40));
    expect(height(), inExclusiveRange(closed, closed + 120));
    for (final reduce in [true, false]) {
      await show(open: false, reduce: reduce);
      expect(height(), closed);
      expect(find.byType(TextField), findsNothing);
    }
  });

  testWidgets('reduced motion mounts and removes details on the first frame',
      (tester) async {
    var open = false;
    await tester.pumpWidget(MaterialApp(
        theme: AppTheme.dark(),
        home: Scaffold(
          body: MediaQuery(
              data: const MediaQueryData(disableAnimations: true),
              child: StatefulBuilder(
                builder: (_, update) => AppCollapsible(
                  expanded: open,
                  compact: true,
                  onChanged: (v) => update(() => open = v),
                  header: const Text('说明'),
                  child: const Text('内容'),
                ),
              )),
        )));
    for (final visible in [true, false]) {
      await tester.tap(find.text('说明'));
      await tester.pump();
      expect(find.text('内容'), visible ? findsOneWidget : findsNothing);
    }
  });
}
