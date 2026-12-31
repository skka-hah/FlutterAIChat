import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/widgets/shared/app_menu.dart';
import 'package:ai_chat/widgets/shared/app_surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

void main() {
  const trigger = ValueKey('anchor');
  const actions = [
    AppMenuItem(value: 1, label: '复制', icon: Icons.copy_outlined),
    AppMenuItem(
        value: 2, label: '编辑', enabled: false, icon: Icons.edit_outlined),
    AppMenuItem(
        value: 3, label: '删除', destructive: true, icon: Icons.delete_outline),
  ];

  Future<List<int>> open(
    WidgetTester tester, {
    List<AppMenuItem<int>> items = actions,
    int? selected,
    Alignment alignment = Alignment.topLeft,
    double keyboard = 0,
    AppThemeSpec? spec,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    final choices = <int>[];
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.fromSpec(spec ?? AppThemeSpec.claude()),
      builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            padding: const EdgeInsets.fromLTRB(0, 40, 0, 24),
            viewInsets: EdgeInsets.only(bottom: keyboard),
          ),
          child: child!),
      home: Scaffold(
          body: SafeArea(
              child: Align(
        alignment: alignment,
        child: AppMenuButton<int>(
          key: trigger,
          tooltip: '操作',
          items: items,
          selectedValue: selected,
          onSelected: choices.add,
          icon: const Icon(Icons.more_horiz),
        ),
      ))),
    ));
    await tester.tap(find.byKey(trigger));
    await tester.pump();
    return choices;
  }

  testWidgets(
      'keyboard skips disabled items, Escape cancels and Enter acts once',
      (tester) async {
    final choices = await open(tester);
    await tester.pumpAndSettle();
    expect(find.byType(Divider), findsOneWidget);
    expect(find.byIcon(Icons.check_rounded), findsNothing);
    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
    expect(find.text('删除'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(choices, isEmpty);
    expect(find.byType(AppMenuRow), findsNothing);
    await tester.tap(find.byKey(trigger));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(choices, [3]);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'open menus follow the triggering control when the window resizes',
      (tester) async {
    await open(tester, alignment: const Alignment(.8, -.7));
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(760, 390);
    await tester.pumpAndSettle();
    final box = tester.getRect(find.byType(AppSurface));
    final button = tester.getRect(find.byKey(trigger));
    expect(box.right, closeTo(button.right, .1));
    expect(box.top, closeTo(button.bottom + 4, .1));
    await tester.tapAt(const Offset(22, 270));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('opening a scrollable list reveals its current choice',
      (tester) async {
    final choices = await open(tester, keyboard: 360, selected: 17, items: [
      for (var i = 1; i <= 18; i++) AppMenuItem(value: i, label: '选项 $i'),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('选项 17').hitTestable(), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(find.text('选项 18').hitTestable(), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(choices, [18]);
  });

  testWidgets(
      'constrained menus open above the keyboard and scroll to the last option',
      (tester) async {
    final choices = await open(tester,
        keyboard: 360,
        alignment: Alignment.bottomRight,
        selected: 1,
        items: [
          for (var i = 1; i <= 18; i++)
            AppMenuItem(value: i, label: '选项 $i', description: '保留完整说明并在必要时换行'),
        ]);
    await tester.pumpAndSettle();
    final box = tester.getRect(find.byType(AppSurface));
    expect(box.top, greaterThanOrEqualTo(52));
    expect(box.bottom, lessThan(tester.getTopLeft(find.byKey(trigger)).dy));
    expect(box.right, lessThanOrEqualTo(378));
    expect(box.width, lessThanOrEqualTo(300));
    await tester.ensureVisible(find.text('选项 18'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('选项 18'));
    await tester.pumpAndSettle();
    expect(choices, [18]);
    expect(tester.takeException(), isNull);
  });

  for (final spec in [AppThemeSpec.claude(), AppThemeSpec.olivePaper()]) {
    testWidgets(
        '${spec.id} menu opens from the anchor, readable without a heavy outline',
        (tester) async {
      await open(tester,
          spec: spec, selected: 1, items: actions.take(2).toList());
      await tester.pump(const Duration(milliseconds: 35));
      final panel = find.byType(AppMenuPanel);
      final fade =
          find.descendant(of: panel, matching: find.byType(Opacity)).first;
      final progress = tester.widget<Opacity>(fade).opacity;
      expect(progress, allOf(greaterThan(0), lessThan(1)));
      await tester.pumpAndSettle();
      expect(tester.widget<Opacity>(fade).opacity, 1);
      final box = tester.getRect(find.byType(AppSurface));
      expect(box.top,
          tester.getBottomLeft(find.byKey(trigger)).dy + spec.core.spacing.xxs);
      expect(box.left, greaterThanOrEqualTo(12));
      expect(box.height, lessThan(140));
      expect(tester.getSize(find.byType(AppMenuRow).first).height,
          greaterThanOrEqualTo(44));
      final surface = tester.widget<Material>(find
          .descendant(
              of: find.byType(AppSurface), matching: find.byType(Material))
          .first);
      expect(surface.color, spec.paper);
      expect((surface.shape! as RoundedRectangleBorder).side.width, 0);
      final row = tester.widget<Material>(find
          .descendant(
              of: find.byType(AppMenuRow).first,
              matching: find.byType(Material))
          .first);
      final fill = Color.alphaBlend(row.color!, surface.color!);
      final text = tester.widget<Text>(find.text('复制')).style!.color!;
      expect((fill.computeLuminance() + .05) / (text.computeLuminance() + .05),
          greaterThanOrEqualTo(4.5));
      expect(find.byIcon(LucideIcons.check), findsOneWidget);
      await tester.tapAt(const Offset(380, 700));
      await tester.pumpAndSettle();
      expect(find.byType(AppMenuPanel), findsNothing);
    });
  }
}
