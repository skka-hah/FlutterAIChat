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
