import 'package:ai_chat/pages/layout_debug_page.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_blocks/assistant_doc_block.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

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
    final menu = tester.widget<PopupMenuButton<Object>>(find.descendant(
      of: font,
      matching:
          find.byWidgetPredicate((item) => item is PopupMenuButton<Object>),
    ));
    expect(menu.popUpAnimationStyle?.duration, Duration.zero);
    expect(menu.popUpAnimationStyle?.reverseDuration, Duration.zero);
    expect(tester.getTopLeft(font).dy,
        greaterThan(tester.getBottomLeft(example).dy));
    await tester.tap(font);
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    final option = find.text('OPPO Sans').last;
    await tester.ensureVisible(option);
    await tester.pumpAndSettle();
    await tester.tap(option);
    await tester.pumpAndSettle();
    expect(find.text('OPPO Sans'), findsOneWidget);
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
    expect(find.text('MiSans').last, findsOneWidget);
    expect(find.text('阿里巴巴普惠体').last, findsOneWidget);
    await tester.tap(find.text('OPPO Sans').last);
    await tester.pumpAndSettle();

    expect(find.text('OPPO Sans'), findsOneWidget);
    expect(find.textContaining('设计感更强一点'), findsOneWidget);
  });
}
