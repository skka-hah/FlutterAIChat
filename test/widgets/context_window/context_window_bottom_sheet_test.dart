import 'package:ai_chat/models/session/context_usage_category.dart';
import 'package:ai_chat/models/session/context_usage_top_item.dart';
import 'package:ai_chat/models/session/context_window_segment.dart';
import 'package:ai_chat/models/session/context_window_snapshot.dart';
import 'package:ai_chat/theme/app_theme_spec.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/theme/app_radius.dart';
import 'package:ai_chat/theme/app_spacing.dart';
import 'package:ai_chat/widgets/context_window/context_window_bottom_sheet.dart';
import 'package:ai_chat/widgets/context_window/context_window_usage_indicator.dart';
import 'package:ai_chat/widgets/shared/app_bottom_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
      'bottom sheet shows usage grid categories top items and collapsed technical details',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          extensions: [
            AppThemeSpec.light(),
            AppSpacing.base(),
            AppRadius.base(),
          ],
        ),
        home: Scaffold(
          body: ContextWindowBottomSheet(
            snapshot: _snapshot(),
          ),
        ),
      ),
    );

    expect(find.byKey(const ValueKey('context-usage-grid')), findsOneWidget);
    expect(find.text('GPT-5.4'), findsOneWidget);
    expect(find.text('压缩预留区 19.5%'), findsOneWidget);
    final sheetScrollable = find.descendant(
      of: find.byKey(const ValueKey('context-window-bottom-sheet')),
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(
      find.text('占用较多的结果'),
      180,
      scrollable: sheetScrollable,
    );
    await tester.pumpAndSettle();
    expect(find.text('占用较多的结果'), findsOneWidget);
    expect(find.text('最近对话'), findsWidgets);
    expect(find.text('工具 / 网页 / 文件结果'), findsWidgets);
    expect(find.text('读取网页 · openai.com/pricing'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('技术细节'),
      180,
      scrollable: sheetScrollable,
    );
    await tester.pumpAndSettle();
    expect(find.text('技术细节'), findsOneWidget);
  });

  testWidgets('usage, details and reserve remain readable with scaled type',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final width in [320.0, 390.0, 430.0, 980.0]) {
      tester.view.physicalSize = Size(width, 640);
      await tester.pumpWidget(MaterialApp(
        key: ValueKey(width),
        theme: width == 390 || width == 980
            ? AppTheme.light()
            : AppTheme.fromSpec(AppThemeSpec.olivePaper()),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
              textScaler: const TextScaler.linear(2), disableAnimations: true),
          child: child!,
        ),
        home: Scaffold(
          body: AppBottomSheetScaffold(
            title: '上下文用量',
            mode: AppBottomSheetMode.fixed80,
            body: ContextWindowBottomSheet(snapshot: _snapshot()),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(tester.widget<Text>(find.text('55%')).semanticsLabel, '上下文已用 55%');
      expect(tester.getRect(find.text('剩余 58.0k')).right,
          lessThanOrEqualTo(width));
      final scroll = find.descendant(
          of: find.byKey(const ValueKey('context-window-bottom-sheet')),
          matching: find.byType(Scrollable));
      await tester.scrollUntilVisible(find.text('技术细节').hitTestable(), 180,
          scrollable: scroll);
      expect(find.text('模型输入'), findsNothing);
      await tester.tap(find.text('技术细节'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('回答预留').hitTestable(), 180,
          scrollable: scroll);
      expect(find.text('回答预留'), findsOneWidget);
      expect(find.text('9.0% / 11.0%'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('page usage hides URL secrets without rewriting search queries',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
            body: ContextWindowBottomSheet(
                snapshot: _snapshot(
          topItems: const [
            ContextUsageTopItem(
                toolName: 'fetch_webpage',
                objectLabel:
                    'https://id:private@example.org/article?token=opaque#detail',
                estimatedTokens: 120,
                shareOfTotalWindow: .001),
            ContextUsageTopItem(
                toolName: 'web_search',
                objectLabel: '如何匹配 ?token= 参数',
                estimatedTokens: 100,
                shareOfTotalWindow: .0008),
          ],
        )))));
    await tester.scrollUntilVisible(
        find.text('读取网页 · example.org/article'), 120);
    expect(find.textContaining('opaque'), findsNothing);
    expect(find.textContaining('private'), findsNothing);
    expect(find.textContaining('如何匹配 ?token= 参数'), findsOneWidget);
  });

  testWidgets('tapping usage indicator opens context window bottom sheet',
      (tester) async {
    final snapshot = _snapshot();

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          extensions: [
            AppThemeSpec.light(),
            AppSpacing.base(),
            AppRadius.base(),
          ],
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => ContextWindowUsageIndicator(
              snapshot: snapshot,
              onTap: () {
                showAppBottomSheet<void>(
                  context: context,
                  mode: AppBottomSheetMode.fixed80,
                  body: ContextWindowBottomSheet(snapshot: snapshot),
                );
              },
            ),
          ),
        ),
      ),
    );

    await tester.tap(
      find.byKey(const ValueKey('context-window-usage-indicator')),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('context-window-bottom-sheet')),
      findsOneWidget,
    );
  });

  testWidgets(
      'sheet stays partial-height when opened as scroll-controlled modal',
      (tester) async {
    final snapshot = _snapshot();

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          extensions: [
            AppThemeSpec.light(),
            AppSpacing.base(),
            AppRadius.base(),
          ],
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () {
                showAppBottomSheet<void>(
                  context: context,
                  mode: AppBottomSheetMode.fixed80,
                  body: ContextWindowBottomSheet(snapshot: snapshot),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    final rect = tester.getRect(
      find.byKey(const ValueKey('context-window-bottom-sheet')),
    );
    final sheetRect = tester.getRect(
      find.byKey(const ValueKey('app-bottom-sheet')),
    );
    final windowHeight =
        tester.view.physicalSize.height / tester.view.devicePixelRatio;
    expect(sheetRect.height, closeTo(windowHeight * 0.8, 2));
    expect(rect.top, greaterThan(sheetRect.top));
    expect(
      find.byKey(const ValueKey('app-bottom-sheet-drag-handle')),
      findsOneWidget,
    );
  });
}

ContextWindowSnapshot _snapshot({List<ContextUsageTopItem>? topItems}) {
  return ContextWindowSnapshot(
    modelName: 'GPT-5.4',
    maxContextTokens: 128000,
    effectiveInputBudget: 104000,
    autoCompactTriggerTokens: 91000,
    totalEstimatedInputTokens: 70000,
    plannerInputUsageRatio: 70000 / 91000,
    totalWindowUsageRatio: 0.546875,
    effectiveInputUsageRatio: 0.6731,
    didCompactHistory: true,
    snapshotCoveredUntilTurnId: 42,
    recentCompletedTurnCount: 3,
    plannerReserveTokens: 12000,
    segments: const [
      ContextWindowSegment(
        type: ContextWindowSegmentType.systemPrompt,
        label: 'system prompt',
        estimatedTokens: 8000,
        shareOfTotalWindow: 0.0625,
        shareOfEffectiveInput: 0.076,
        isPlannerVisible: true,
      ),
      ContextWindowSegment(
        type: ContextWindowSegmentType.currentTurnTranscript,
        label: 'current turn transcript',
        estimatedTokens: 18000,
        shareOfTotalWindow: 0.14,
        shareOfEffectiveInput: 0.17,
        isPlannerVisible: true,
      ),
      ContextWindowSegment(
        type: ContextWindowSegmentType.reservedOutput,
        label: 'reserved output',
        estimatedTokens: 12000,
        shareOfTotalWindow: 0.09,
        shareOfEffectiveInput: 0.11,
        isPlannerVisible: false,
      ),
    ],
    categories: const [
      ContextUsageCategory(
        type: ContextUsageCategoryType.recentConversation,
        label: '最近对话',
        estimatedTokens: 22000,
        shareOfTotalWindow: 0.1719,
      ),
      ContextUsageCategory(
        type: ContextUsageCategoryType.toolResults,
        label: '工具 / 网页 / 文件结果',
        estimatedTokens: 18000,
        shareOfTotalWindow: 0.1406,
      ),
      ContextUsageCategory(
        type: ContextUsageCategoryType.historySummary,
        label: '历史摘要',
        estimatedTokens: 14000,
        shareOfTotalWindow: 0.1094,
      ),
      ContextUsageCategory(
        type: ContextUsageCategoryType.systemSettings,
        label: '系统设定',
        estimatedTokens: 12000,
        shareOfTotalWindow: 0.0938,
      ),
    ],
    topItems: topItems ??
        const [
          ContextUsageTopItem(
            toolName: 'fetch_webpage',
            objectLabel: 'openai.com/pricing',
            estimatedTokens: 12000,
            shareOfTotalWindow: 0.0938,
          ),
          ContextUsageTopItem(
            toolName: 'Read',
            objectLabel: 'README.md',
            estimatedTokens: 6000,
            shareOfTotalWindow: 0.0469,
          ),
        ],
  );
}
