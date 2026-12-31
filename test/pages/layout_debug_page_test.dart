import 'package:ai_chat/pages/layout_debug_page.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_blocks/assistant_doc_block.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

void main() {
  testWidgets('narrow large-type preview keeps both selectors reachable',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: true),
        child: child!,
      ),
      home: const LayoutDebugPage(),
    ));
    await tester.pumpAndSettle();
    final font = find.byKey(const ValueKey('layout-debug-font-picker'));
    final example = find.byKey(const ValueKey('layout-debug-case-picker'));
    expect(tester.getSize(font).height, greaterThanOrEqualTo(44));
    expect(tester.getTopLeft(font).dy,
        greaterThan(tester.getBottomLeft(example).dy));
    await tester.tap(font);
    await tester.pump();
    expect(find.byIcon(LucideIcons.check), findsOneWidget);
    final option = find.text('系统无衬线').last;
    final animation = ModalRoute.of(tester.element(option))!.animation!;
    expect(animation.status, AnimationStatus.completed);
    await tester.ensureVisible(option);
    await tester.pumpAndSettle();
    await tester.tap(option);
    await tester.pump();
    expect(animation.status, AnimationStatus.dismissed);
    expect(find.text('Noto Sans CJK SC'), findsNothing);
    expect(find.text('系统无衬线'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('layout debug page shows the first built-in case', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: const LayoutDebugPage(),
      ),
    );

    await tester.pumpAndSettle();

    expect(find.text('文档排版调试'), findsOneWidget);
    expect(find.text('基础长文'), findsWidgets);
    expect(find.byType(AssistantDocBlock), findsWidgets);
  });

  testWidgets('layout debug page switches between built-in cases', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: const LayoutDebugPage(),
      ),
    );

    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('layout-debug-case-picker')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('复杂结构').last);
    await tester.pumpAndSettle();

    expect(find.text('复杂结构'), findsWidgets);
    expect(find.textContaining('方案评估'), findsOneWidget);
  });

  testWidgets('layout debug page shows full assistant response details', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: const LayoutDebugPage(),
      ),
    );

    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('layout-debug-case-picker')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('完整助手回复').last);
    await tester.pumpAndSettle();

    expect(find.text('RESEARCH SUMMARY'), findsOneWidget);
    expect(find.textContaining('先梳理结构，再补充关键表格'), findsOneWidget);
    expect(find.byType(AssistantDocBlock), findsNWidgets(2));
  });

  testWidgets('layout debug page supports multilingual mixed document case', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: const LayoutDebugPage(),
      ),
    );

    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('layout-debug-case-picker')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('多语言混排').last);
    await tester.pumpAndSettle();

    expect(find.textContaining('Multilingual Layout Review'), findsOneWidget);
    expect(
        find.textContaining('The English section is useful'), findsOneWidget);
    expect(find.textContaining('日本語の文章では'), findsOneWidget);
    expect(find.textContaining('هذه الفقرة القصيرة'), findsOneWidget);
  });

  testWidgets('layout debug page switches preview font in memory only', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: const LayoutDebugPage(),
      ),
    );

    await tester.pumpAndSettle();

    expect(find.text('默认对照'), findsOneWidget);
    expect(find.textContaining('Anthropic Sans + Noto Sans CJK SC fallback'),
        findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('layout-debug-font-picker')));
    await tester.pumpAndSettle();
    expect(find.text('Noto Sans CJK SC').last, findsOneWidget);
    expect(find.text('系统无衬线').last, findsOneWidget);
    await tester.tap(find.text('系统无衬线').last);
    await tester.pumpAndSettle();

    expect(find.text('系统无衬线'), findsOneWidget);
    expect(find.textContaining('仅使用当前设备系统默认无衬线回退链路'), findsOneWidget);
  });
}
