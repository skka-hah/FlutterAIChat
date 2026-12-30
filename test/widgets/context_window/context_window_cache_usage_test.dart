import 'package:ai_chat/models/debug/debug_cache_panel_projection.dart';
import 'package:ai_chat/models/session/context_window_snapshot.dart';
import 'package:ai_chat/providers/context_window_cache_provider.dart';
import 'package:ai_chat/services/debug/llm_cache_stats_service.dart';
import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/context_window/context_window_bottom_sheet.dart';
import 'package:ai_chat/widgets/context_window/context_window_cache_usage.dart';
import 'package:ai_chat/widgets/shared/app_bottom_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('context details show token-weighted cache usage at large type',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final result = await _sample([
      'totalInputTokens=400 cacheHitInputTokens=300',
      'totalInputTokens=100',
    ]);
    expect(result.summary.tokenHitRate, 0.75);
    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpWidget(_panel(result));
    await tester.pumpAndSettle();

    final cacheTitle = find.text('缓存命中率');
    final rate = find.text('75.0%');
    expect(cacheTitle.hitTestable(), findsOneWidget);
    expect(rate.hitTestable(), findsOneWidget);
    expect(
      find.text('本对话最近 2 次规划 · 已报告输入中 300 / 400 tokens 从缓存读取'),
      findsOneWidget,
    );

    tester.view.physicalSize = const Size(320, 640);
    await tester.pumpWidget(_panel(result, textScale: 2));
    await tester.pumpAndSettle();
    final scroll = find.descendant(
      of: find.byKey(const ValueKey('context-window-bottom-sheet')),
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(rate.hitTestable(), 90, scrollable: scroll);
    expect(rate.hitTestable(), findsOneWidget);
    expect(tester.getRect(rate).right, lessThanOrEqualTo(320));
    expect(tester.takeException(), isNull);
  });

  testWidgets('context details distinguish zero cache reads and missing use',
      (tester) async {
    final unreported = await _sample(['totalInputTokens=100']);
    await tester.pumpWidget(_panel(unreported));
    await tester.pumpAndSettle();
    expect(find.text('未报告'), findsOneWidget);
    expect(find.text('0.0%'), findsNothing);

    final zero = await _sample(['totalInputTokens=100 cacheHitInputTokens=0']);
    await tester.pumpWidget(_panel(zero));
    await tester.pumpAndSettle();
    expect(find.text('未报告'), findsNothing);
    expect(find.text('0.0%'), findsOneWidget);
  });
}

Future<DebugCachePanelProjection> _sample(List<String> fields) {
  const event = '2026-12-30T10:00:00.000+08:00 INFO [trace] '
      '[ConfigurableHttpLLM] llm.request.done';
  return LlmCacheStatsService().readFromLines([
    for (final field in fields) '$event $field',
  ]);
}

Widget _panel(DebugCachePanelProjection projection, {double textScale = 1}) =>
    ProviderScope(
      key: ObjectKey(projection),
      overrides: [
        contextWindowCacheStatsProvider(11).overrideWith((ref) => projection),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(textScale),
              disableAnimations: true),
          child: child!,
        ),
        home: const Scaffold(
          body: AppBottomSheetScaffold(
            title: '上下文用量',
            mode: AppBottomSheetMode.fixed80,
            body: ContextWindowBottomSheet(
              cacheUsage: ContextWindowCacheUsage(groupId: 11),
              snapshot: ContextWindowSnapshot(
                modelName: 'DeepSeek V4 Pro',
                maxContextTokens: 128000,
                effectiveInputBudget: 104000,
                autoCompactTriggerTokens: 91000,
                totalEstimatedInputTokens: 64000,
                plannerInputUsageRatio: 0.70,
                totalWindowUsageRatio: 0.5,
                effectiveInputUsageRatio: 0.61,
                didCompactHistory: false,
                snapshotCoveredUntilTurnId: null,
                recentCompletedTurnCount: 1,
                segments: [],
              ),
            ),
          ),
        ),
      ),
    );
