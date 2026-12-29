import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/widgets/confirm_dialog.dart';
import 'package:ai_chat/widgets/shared/app_toolbar_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('modal surfaces and transient text follow each built-in theme', () {
    for (final spec in AppThemeSpec.builtInThemes()) {
      final theme = AppTheme.fromSpec(spec);
      expect(theme.dialogTheme.barrierColor,
          theme.bottomSheetTheme.modalBarrierColor);
      expect(theme.dialogTheme.backgroundColor, spec.paper);
      expect(theme.bottomSheetTheme.backgroundColor, spec.paper);
      final notice = theme.snackBarTheme;
      final hint = theme.tooltipTheme;
      expect(notice.backgroundColor, spec.primaryText);
      expect((hint.decoration! as BoxDecoration).color, spec.primaryText);
      for (final style in [notice.contentTextStyle!, hint.textStyle!]) {
        final contrast = (style.color!.computeLuminance() + .05) /
            (spec.primaryText.computeLuminance() + .05);
        expect(contrast, greaterThanOrEqualTo(4.5));
      }
    }
  });

  group('ConfirmDialog', () {
    late int confirmations;
    setUp(() => confirmations = 0);

    Future<void> open(WidgetTester tester,
        {String? content, String action = '删除'}) async {
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              autofocus: true,
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => ConfirmDialog(
                  title: '删除对话',
                  content: content ?? '删除后无法恢复。',
                  confirmText: action,
                  onConfirm: () => confirmations++,
                ),
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
    }

    testWidgets('Enter cancels by default and Tab explicitly selects delete',
        (tester) async {
      await open(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byType(ConfirmDialog), findsNothing);
      expect(confirmations, 0);
      expect(Focus.of(tester.element(find.text('打开'))).hasFocus, isTrue);

      await open(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(confirmations, 1);
    });

    testWidgets('Escape, outside taps and stale actions never confirm',
        (tester) async {
      await open(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(ConfirmDialog), findsNothing);

      await open(tester);
      final confirm = tester.widget<FilledButton>(find.byType(FilledButton));
      await tester.tapAt(const Offset(2, 2));
      confirm.onPressed!();
      await tester.pumpAndSettle();
      expect(confirmations, 0);
      expect(find.text('打开'), findsOneWidget);
    });

    testWidgets('a wide dialog limits line length and runs its action once',
        (tester) async {
      await open(tester, content: '这组问答和对应的附件将一起删除。' * 10);
      final actions = find.byType(FilledButton);
      final dialog = find
          .descendant(
              of: find.byType(AlertDialog), matching: find.byType(Material))
          .first;
      expect(tester.getSize(dialog).width, 440);
      final confirm = tester.widget<FilledButton>(actions).onPressed!;
      await tester.tap(actions);
      confirm();
      await tester.pumpAndSettle();
      expect(confirmations, 1);
      expect(find.text('打开'), findsOneWidget);
    });

    testWidgets(
        'large text leaves both actions above the keyboard while reading',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 620);
      tester.view.viewInsets = const FakeViewPadding(bottom: 280);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await open(tester, content: '这条对话及相关附件会一起删除。' * 10, action: '确认删除对话');
      final buttons = [find.byType(OutlinedButton), find.byType(FilledButton)];
      final initial = buttons.map(tester.getRect).toList();
      for (final button in initial) {
        expect(button.shortestSide, greaterThanOrEqualTo(44));
        expect(button.bottom, lessThanOrEqualTo(340));
      }
      expect(initial.first.overlaps(initial.last), isFalse);
      await tester.drag(
          find.byType(SingleChildScrollView), const Offset(0, -160));
      await tester.pumpAndSettle();
      expect(find.text('删除对话').hitTestable(), findsNothing);
      expect(buttons.map(tester.getRect), initial);
      await tester.tap(buttons.last);
      await tester.pumpAndSettle();
      expect(confirmations, 1);
    });
  });

  testWidgets(
      'long press shows a hint without firing the action or covering it',
      (tester) async {
    const label = '查看上下文用量';
    var taps = 0;
    await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Center(
              child: AppToolbarButton(
            tooltip: label,
            icon: Icons.info_outline,
            onPressed: () => taps++,
          )),
        )));
    final trigger = find.byTooltip(label);
    await tester.longPress(trigger);
    await tester.pumpAndSettle();
    final hint = find.text(label, findRichText: true);
    expect(
        tester.getBottomLeft(hint).dy, lessThan(tester.getTopLeft(trigger).dy));
    expect(taps, 0);
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    expect(taps, 1);
    expect(hint, findsNothing);
  });

  testWidgets(
      'a floating notice wraps, keeps input focus and dismisses on swipe',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.fromSpec(AppThemeSpec.olivePaper()),
      home: Scaffold(body: TextField(focusNode: focus, autofocus: true)),
    ));
    await tester.pumpAndSettle();
    const message = '正在停止回答，草稿已保留，请稍后再发送。';
    ScaffoldMessenger.of(tester.element(find.byType(TextField)))
        .showSnackBar(const SnackBar(content: Text(message)));
    await tester.pumpAndSettle();
    final text = find.text(message);
    final notice = tester.getRect(text);
    expect(notice.height, greaterThan(40));
    expect(notice.bottom, lessThan(524));
    expect(focus.hasFocus, isTrue);
    await tester.fling(text, const Offset(0, 180), 800);
    await tester.pumpAndSettle();
    expect(text, findsNothing);
    expect(focus.hasFocus, isTrue);
  });
}
