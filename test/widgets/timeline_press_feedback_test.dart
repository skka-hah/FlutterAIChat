import 'package:ai_chat/theme/app_theme.dart';
import 'package:ai_chat/widgets/chat_blocks/latest_message_running_status_tail.dart';
import 'package:ai_chat/widgets/chat_blocks/reasoning_section.dart';
import 'package:ai_chat/widgets/chat_blocks/user_anchor_bubble.dart';
import 'package:ai_chat/widgets/tool_renderers/research_tool_card_shell.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/press_feedback.dart';

/// The chat page paints an opaque background above the Scaffold Material.
/// Controls in the timeline must show press feedback above it.
void main() {
  const target = ValueKey('target');

  Future<void> pumpTimeline(WidgetTester tester, Widget child,
      {bool reduced = false}) {
    final theme = AppTheme.light();
    return tester.pumpWidget(MaterialApp(
      theme: theme,
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduced),
        child: Scaffold(
          body: Stack(children: [
            Positioned.fill(
                child: DecoratedBox(
                    decoration:
                        BoxDecoration(color: theme.scaffoldBackgroundColor))),
            ListView(padding: const EdgeInsets.all(16), children: [
              KeyedSubtree(key: target, child: child),
            ]),
          ]),
        ),
      ),
    ));
  }

  for (final reduced in [false, true]) {
    final suffix = reduced ? ' with reduced motion' : '';

    testWidgets('reasoning header$suffix', (tester) async {
      await pumpTimeline(
          tester,
          const ReasoningSection(
              text: '先比较两个方案。',
              variant: ReasoningSectionVariant.finalAnswerCollapsible,
              initiallyExpanded: false),
          reduced: reduced);
      await expectVisiblePressFeedback(
          tester,
          find.descendant(
              of: find.byKey(target), matching: find.byType(InkWell)));
    });

    testWidgets('expandable tool row$suffix', (tester) async {
      var taps = 0;
      await pumpTimeline(
          tester,
          ResearchToolCardShell(
            toolName: 'web_search',
            actionLabel: '搜索',
            primaryText: 'Flutter 按压反馈',
            statusLabel: '完成',
            statusColor: Colors.green,
            detailHint: '查看来源',
            onTap: () => taps++,
          ),
          reduced: reduced);
      await expectVisiblePressFeedback(
          tester,
          find.descendant(
              of: find.byKey(target), matching: find.byType(InkWell)));
      expect(taps, 1);
    });
  }

  testWidgets('long-press-only bubble tints only while held', (tester) async {
    await pumpTimeline(
        tester,
        GestureDetector(
          onLongPressStart: (_) {},
          child: const UserAnchorBubble(
              text: '帮我整理今天的待办', longPressFeedback: true),
        ));
    final bubble = find.byType(UserAnchorBubble);
    final text = find.text('帮我整理今天的待办');
    final probe = PressFeedbackProbe(tester, bubble);
    final normal = await probe.capture();

    // A tap or a scroll start leaves the bubble unchanged.
    final tap = await tester.startGesture(tester.getCenter(text));
    await tester.pump(const Duration(milliseconds: 60));
    await tap.up();
    await tester.pump(const Duration(milliseconds: 16));
    expect(PressFeedbackProbe.difference(normal, await probe.capture()),
        lessThan(.05));
    await tester.pumpAndSettle();

    final scroll = await tester.startGesture(tester.getCenter(text));
    await tester.pump(const Duration(milliseconds: 30));
    await scroll.moveBy(const Offset(0, -30));
    await tester.pump(const Duration(milliseconds: 200));
    expect(PressFeedbackProbe.difference(normal, await probe.capture()),
        lessThan(.05));
    await scroll.up();
    await tester.pumpAndSettle();

    // Holding shows the tint before the menu opens.
    final hold = await tester.startGesture(tester.getCenter(text));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump(const Duration(milliseconds: 100));
    expect(PressFeedbackProbe.difference(normal, await probe.capture()),
        greaterThan(1));
    await hold.cancel();
    await tester.pumpAndSettle();
    expect(PressFeedbackProbe.difference(normal, await probe.capture()),
        lessThan(.05));
  });

  testWidgets('a bubble without a long-press menu shows nothing',
      (tester) async {
    await pumpTimeline(tester, const UserAnchorBubble(text: '只读'));
    await expectNoPressFeedback(tester, find.text('只读'));
  });

  testWidgets('running tail tints while held for its menu', (tester) async {
    await pumpTimeline(tester,
        LatestMessageRunningStatusTail(statusText: '正在规划', onLongPress: () {}));
    final tail = find.byKey(target);
    final probe = PressFeedbackProbe(tester, tail);
    final normal = await probe.capture();
    final hold = await tester.startGesture(tester.getCenter(tail));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump(const Duration(milliseconds: 100));
    expect(PressFeedbackProbe.difference(normal, await probe.capture()),
        greaterThan(.1));
    await hold.cancel();
    await tester.pump(const Duration(seconds: 1));
  });
}
