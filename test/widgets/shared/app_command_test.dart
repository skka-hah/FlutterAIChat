import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/shared/app_command.dart';
import 'package:ai_chat/widgets/shared/app_menu.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final results = <String>[];
  setUp(results.clear);

  Future<void> mount(WidgetTester tester, {String? match = '整理'}) async {
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: Stack(fit: StackFit.expand, children: [
          TextButton(
              onPressed: () => results.add('底层'), child: const Text('打开')),
          AppCommand<String>(
            semanticLabel: '补全建议',
            anchorBuilder: () => const Rect.fromLTWH(40, 400, 260, 40),
            items: [
              if (match != null) ...[
                AppMenuItem(value: match, label: match, description: '补全文字'),
                const AppMenuItem(value: '禁用', label: '禁用', enabled: false),
              ],
            ],
            onSelected: results.add,
            onDismiss: () => results.add('取消'),
          ),
        ]),
      ),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('command suggestions keep the anchored menu and disabled rows',
      (tester) async {
    await mount(tester);
    expect(find.byType(AppMenuPanel), findsOneWidget);
    expect(tester.getBottomLeft(find.text('禁用')).dy, lessThan(400));
    expect(tester.getSize(find.byType(AppMenuRow).first).height,
        greaterThanOrEqualTo(44));
    await tester.tap(find.text('禁用'));
    expect(results, isEmpty);
    await tester.tap(find.text('整理'));
    expect(results, ['整理']);
    await tester.tapAt(const Offset(12, 12));
    expect(results, ['整理', '取消']);
  });

  testWidgets('filtering cannot retarget the row under a held pointer',
      (tester) async {
    await mount(tester);
    final press = await tester.startGesture(tester.getCenter(find.text('整理')));
    await mount(tester, match: '检查');
    await press.up();
    expect(results, isEmpty);
    await tester.tap(find.text('检查'));
    expect(results, ['检查']);
  });

  testWidgets('no matches leave the host interactive', (tester) async {
    await mount(tester, match: null);
    expect(find.byType(AppMenuPanel), findsNothing);
    await tester.tapAt(const Offset(12, 12));
    expect(results, ['底层']);
  });
}
